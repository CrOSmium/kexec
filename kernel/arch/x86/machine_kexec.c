// SPDX-License-Identifier: GPL-2.0-only
/*
 * x86_64 kexec transition support for Linux 4.14.
 */

#define pr_fmt(fmt) "kexec_mod_x86: " fmt

#include <linux/mm.h>
#include <linux/string.h>
#include <linux/gfp.h>
#include <linux/reboot.h>
#include <linux/numa.h>
#include <linux/io.h>
#include <linux/ioport.h>
#include <linux/suspend.h>
#include <linux/vmalloc.h>
#include <linux/mem_encrypt.h>

#include <asm/init.h>
#include <asm/pgtable.h>
#include <asm/tlbflush.h>
#include <asm/mmu_context.h>
#include <asm/io_apic.h>
#include <asm/debugreg.h>
#include <asm/setup.h>
#include <asm/set_memory.h>

#include "kexec.h"
#include "kexec_compat.h"

typedef int (*kernel_ident_mapping_init_t)(struct x86_mapping_info *info,
						   pgd_t *pgd_page,
						   unsigned long pstart,
						   unsigned long pend);

static kernel_ident_mapping_init_t kernel_ident_mapping_init_ptr;
static unsigned long *sme_me_mask_ptr;
#ifdef CONFIG_X86_IO_APIC
static void (*disable_io_apic_ptr)(void);
#endif

static bool kexec_x86_resolve_symbols(void)
{
	if (kernel_ident_mapping_init_ptr)
		return true;

	kernel_ident_mapping_init_ptr = kexec_ksym("kernel_ident_mapping_init");
	sme_me_mask_ptr = kexec_ksym("sme_me_mask");
#ifdef CONFIG_X86_IO_APIC
	disable_io_apic_ptr = kexec_ksym("disable_IO_APIC");
#endif

	return !!kernel_ident_mapping_init_ptr;
}

static bool kexec_x86_sme_active(void)
{
	return sme_me_mask_ptr && *sme_me_mask_ptr;
}

static void free_transition_pgtable(struct kimage *image)
{
	free_page((unsigned long)image->arch.p4d);
	image->arch.p4d = NULL;
	free_page((unsigned long)image->arch.pud);
	image->arch.pud = NULL;
	free_page((unsigned long)image->arch.pmd);
	image->arch.pmd = NULL;
	free_page((unsigned long)image->arch.pte);
	image->arch.pte = NULL;
}

static int init_transition_pgtable(struct kimage *image, pgd_t *pgd)
{
	p4d_t *p4d;
	pud_t *pud;
	pmd_t *pmd;
	pte_t *pte;
	unsigned long vaddr, paddr;
	int result = -ENOMEM;

	vaddr = (unsigned long)relocate_kernel;
	paddr = __pa(page_address(image->control_code_page) + PAGE_SIZE);
	pgd += pgd_index(vaddr);
	if (!pgd_present(*pgd)) {
		p4d = (p4d_t *)get_zeroed_page(GFP_KERNEL);
		if (!p4d)
			goto err;
		image->arch.p4d = p4d;
		*pgd = __pgd(__pa(p4d) | _KERNPG_TABLE);
	}
	p4d = p4d_offset(pgd, vaddr);
	if (!p4d_present(*p4d)) {
		pud = (pud_t *)get_zeroed_page(GFP_KERNEL);
		if (!pud)
			goto err;
		image->arch.pud = pud;
		*p4d = __p4d(__pa(pud) | _KERNPG_TABLE);
	}
	pud = pud_offset(p4d, vaddr);
	if (!pud_present(*pud)) {
		pmd = (pmd_t *)get_zeroed_page(GFP_KERNEL);
		if (!pmd)
			goto err;
		image->arch.pmd = pmd;
		*pud = __pud(__pa(pmd) | _KERNPG_TABLE);
	}
	pmd = pmd_offset(pud, vaddr);
	if (!pmd_present(*pmd)) {
		pte = (pte_t *)get_zeroed_page(GFP_KERNEL);
		if (!pte)
			goto err;
		image->arch.pte = pte;
		*pmd = __pmd(__pa(pte) | _KERNPG_TABLE);
	}
	pte = pte_offset_kernel(pmd, vaddr);
	set_pte(pte, pfn_pte(paddr >> PAGE_SHIFT, PAGE_KERNEL_EXEC_NOENC));
	return 0;
err:
	return result;
}

static void *alloc_pgt_page(void *data)
{
	struct kimage *image = data;
	struct page *page;
	void *p = NULL;

	page = kimage_alloc_control_pages(image, 0);
	if (page) {
		p = page_address(page);
		clear_page(p);
	}

	return p;
}

static int map_system_ram_resource(struct x86_mapping_info *info, pgd_t *pgd,
				   struct resource *res)
{
	unsigned long start, end;
	int ret;

	for (; res; res = res->sibling) {
		if (res->child) {
			ret = map_system_ram_resource(info, pgd, res->child);
			if (ret)
				return ret;
		}

		if ((res->flags & IORESOURCE_SYSTEM_RAM) != IORESOURCE_SYSTEM_RAM)
			continue;
		if (!(res->flags & IORESOURCE_BUSY))
			continue;

		start = res->start & PAGE_MASK;
		end = PAGE_ALIGN(res->end + 1);
		if (end <= start)
			continue;

		ret = kernel_ident_mapping_init_ptr(info, pgd, start, end);
		if (ret)
			return ret;
	}

	return 0;
}

static int init_pgtable(struct kimage *image, unsigned long start_pgtable)
{
	struct x86_mapping_info info = {
		.alloc_pgt_page = alloc_pgt_page,
		.context = image,
		.page_flag = __PAGE_KERNEL_LARGE_EXEC,
		.kernpg_flag = _KERNPG_TABLE_NOENC,
	};
	unsigned long mstart, mend;
	pgd_t *level4p;
	int result;
	int i;

	level4p = (pgd_t *)__va(start_pgtable);
	clear_page(level4p);

	result = map_system_ram_resource(&info, level4p, iomem_resource.child);
	if (result)
		return result;

	for (i = 0; i < image->nr_segments; i++) {
		mstart = image->segment[i].mem;
		mend = mstart + image->segment[i].memsz;

		result = kernel_ident_mapping_init_ptr(&info, level4p,
						       mstart, mend);
		if (result)
			return result;
	}

	return init_transition_pgtable(image, level4p);
}

static void set_idt(void *newidt, u16 limit)
{
	struct desc_ptr curidt;

	curidt.size = limit;
	curidt.address = (unsigned long)newidt;

	asm volatile("lidtq %0\n" : : "m"(curidt));
}

static void set_gdt(void *newgdt, u16 limit)
{
	struct desc_ptr curgdt;

	curgdt.size = limit;
	curgdt.address = (unsigned long)newgdt;

	asm volatile("lgdtq %0\n" : : "m"(curgdt));
}

static void load_segments(void)
{
	asm volatile(
		"\tmovl %0,%%ds\n"
		"\tmovl %0,%%es\n"
		"\tmovl %0,%%ss\n"
		"\tmovl %0,%%fs\n"
		"\tmovl %0,%%gs\n"
		: : "a"(__KERNEL_DS) : "memory");
}

int machine_kexec_prepare(struct kimage *image)
{
	unsigned long start_pgtable;
	int result;

	if (!kexec_x86_resolve_symbols())
		return -ENOENT;

	start_pgtable = page_to_pfn(image->control_code_page) << PAGE_SHIFT;

	result = init_pgtable(image, start_pgtable);
	if (result)
		return result;

	return 0;
}

void machine_kexec_cleanup(struct kimage *image)
{
	free_transition_pgtable(image);
}

void machine_kexec(struct kimage *image)
{
	unsigned long page_list[PAGES_NR];
	void *control_page;

#ifdef CONFIG_KEXEC_JUMP
	if (image->preserve_context)
		save_processor_state();
#endif

	local_irq_disable();
	hw_breakpoint_disable();

#ifdef CONFIG_X86_IO_APIC
	if (image->preserve_context && disable_io_apic_ptr)
		disable_io_apic_ptr();
#endif

	control_page = page_address(image->control_code_page) + PAGE_SIZE;
	memcpy(control_page, relocate_kernel, KEXEC_CONTROL_CODE_MAX_SIZE);

	page_list[PA_CONTROL_PAGE] = virt_to_phys(control_page);
	page_list[VA_CONTROL_PAGE] = (unsigned long)control_page;
	page_list[PA_TABLE_PAGE] =
		(unsigned long)__pa(page_address(image->control_code_page));
	page_list[PA_SWAP_PAGE] = page_to_pfn(image->swap_page) << PAGE_SHIFT;

	load_segments();
	set_gdt(phys_to_virt(0), 0);
	set_idt(phys_to_virt(0), 0);

	image->start = relocate_kernel((unsigned long)image->head,
				       (unsigned long)page_list,
				       image->start,
				       image->preserve_context,
				       kexec_x86_sme_active());

#ifdef CONFIG_KEXEC_JUMP
	if (image->preserve_context)
		restore_processor_state();
#endif
}

int arch_kexec_post_alloc_pages(void *vaddr, unsigned int pages, gfp_t gfp)
{
	if (!kexec_x86_sme_active())
		return 0;

	return set_memory_decrypted((unsigned long)vaddr, pages);
}

void arch_kexec_pre_free_pages(void *vaddr, unsigned int pages)
{
	if (kexec_x86_sme_active())
		set_memory_encrypted((unsigned long)vaddr, pages);
}

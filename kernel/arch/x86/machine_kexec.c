// SPDX-License-Identifier: GPL-2.0-only
/*
 * x86_64 kexec transition support for Linux 3.18, 4.x, 5.4, and 5.15.
 */

#define pr_fmt(fmt) "kexec_mod_x86: " fmt

#include <linux/mm.h>
#include <linux/version.h>
#include <linux/string.h>
#include <linux/gfp.h>
#include <linux/reboot.h>
#include <linux/numa.h>
#include <linux/ftrace.h>
#include <linux/io.h>
#include <linux/ioport.h>
#include <linux/suspend.h>
#include <linux/vmalloc.h>
#if LINUX_VERSION_CODE >= KERNEL_VERSION(4, 14, 0)
#include <linux/mem_encrypt.h>
#endif

#include <asm/init.h>
#include <asm/pgtable.h>
#include <asm/tlbflush.h>
#include <asm/mmu_context.h>
#if LINUX_VERSION_CODE < KERNEL_VERSION(4, 0, 0)
#include <asm/hw_irq.h>
#else
#include <asm/io_apic.h>
#endif
#include <asm/debugreg.h>
#include <asm/setup.h>
#if LINUX_VERSION_CODE >= KERNEL_VERSION(4, 14, 0)
#include <asm/set_memory.h>
#endif

#include "kexec.h"
#include "kexec_compat.h"

#if defined(__x86_64__)
extern unsigned char relocate_kernel[];
extern const unsigned long kexec_control_code_size;
#else
/* Provided by arch-specific relocate stub. */
extern unsigned long relocate_kernel(unsigned long indirection_page,
			     unsigned long control_page,
			     unsigned long start_address,
			     unsigned int has_pae,
			     unsigned int preserve_context);
#endif

typedef int (*kernel_ident_mapping_init_t)(struct x86_mapping_info *info,
						   pgd_t *pgd_page,
						   unsigned long pstart,
						   unsigned long pend);

static kernel_ident_mapping_init_t kernel_ident_mapping_init_ptr;
#if LINUX_VERSION_CODE >= KERNEL_VERSION(4, 14, 0)
static unsigned long *sme_me_mask_ptr;
#endif
#ifdef CONFIG_X86_IO_APIC
static void (*disable_io_apic_ptr)(void);
#endif

static bool kexec_x86_resolve_symbols(void)
{
	if (kernel_ident_mapping_init_ptr)
		return true;

	kernel_ident_mapping_init_ptr = kexec_ksym("kernel_ident_mapping_init");
#if LINUX_VERSION_CODE >= KERNEL_VERSION(4, 14, 0)
	sme_me_mask_ptr = kexec_ksym("sme_me_mask");
#endif
#ifdef CONFIG_X86_IO_APIC
	disable_io_apic_ptr = kexec_ksym("disable_IO_APIC");
#endif

	return !!kernel_ident_mapping_init_ptr;
}

#if LINUX_VERSION_CODE >= KERNEL_VERSION(4, 14, 0)
static bool kexec_x86_sme_active(void)
{
	return sme_me_mask_ptr && *sme_me_mask_ptr;
}
#endif

static void free_transition_pgtable(struct kimage *image)
{
#if LINUX_VERSION_CODE >= KERNEL_VERSION(4, 12, 0)
	free_page((unsigned long)image->arch.p4d);
	image->arch.p4d = NULL;
#endif
	free_page((unsigned long)image->arch.pud);
	image->arch.pud = NULL;
	free_page((unsigned long)image->arch.pmd);
	image->arch.pmd = NULL;
	free_page((unsigned long)image->arch.pte);
	image->arch.pte = NULL;
}

static int init_transition_pgtable(struct kimage *image, pgd_t *pgd)
{
#if LINUX_VERSION_CODE >= KERNEL_VERSION(4, 12, 0)
	p4d_t *p4d;
#endif
	pud_t *pud;
	pmd_t *pmd;
	pte_t *pte;
	unsigned long vaddr, paddr;
	int result = -ENOMEM;

	vaddr = (unsigned long)relocate_kernel;
	paddr = __pa(page_address(image->control_code_page) + PAGE_SIZE);
	pgd += pgd_index(vaddr);
#if LINUX_VERSION_CODE >= KERNEL_VERSION(4, 12, 0)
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
#else
	if (!pgd_present(*pgd)) {
		pud = (pud_t *)get_zeroed_page(GFP_KERNEL);
		if (!pud)
			goto err;
		image->arch.pud = pud;
		set_pgd(pgd, __pgd(__pa(pud) | _KERNPG_TABLE));
	}
	pud = pud_offset(pgd, vaddr);
#endif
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
#if LINUX_VERSION_CODE >= KERNEL_VERSION(4, 14, 0)
	set_pte(pte, pfn_pte(paddr >> PAGE_SHIFT, PAGE_KERNEL_EXEC_NOENC));
#else
	set_pte(pte, pfn_pte(paddr >> PAGE_SHIFT, PAGE_KERNEL_EXEC));
#endif
	return 0;
err:
	free_transition_pgtable(image);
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

#if defined(__x86_64__)
static inline void *kexec_control_page(struct kimage *image)
{
	return page_address(image->control_code_page) + PAGE_SIZE;
}
#endif

#if LINUX_VERSION_CODE >= KERNEL_VERSION(4, 14, 0)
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
#endif

static int init_pgtable(struct kimage *image, unsigned long start_pgtable)
{
	struct x86_mapping_info info = {
		.alloc_pgt_page = alloc_pgt_page,
		.context = image,
#if LINUX_VERSION_CODE >= KERNEL_VERSION(4, 14, 0)
		.page_flag = __PAGE_KERNEL_LARGE_EXEC,
		.kernpg_flag = _KERNPG_TABLE_NOENC,
#else
		.pmd_flag = __PAGE_KERNEL_LARGE_EXEC,
#endif
	};
	unsigned long mstart, mend;
	pgd_t *level4p;
	int result;
	int i;

	level4p = (pgd_t *)__va(start_pgtable);
	clear_page(level4p);

#if LINUX_VERSION_CODE >= KERNEL_VERSION(4, 14, 0)
	result = map_system_ram_resource(&info, level4p, iomem_resource.child);
	if (result)
		return result;
#else
	for (i = 0; i < nr_pfn_mapped; i++) {
		mstart = pfn_mapped[i].start << PAGE_SHIFT;
		mend = pfn_mapped[i].end << PAGE_SHIFT;

		result = kernel_ident_mapping_init_ptr(&info, level4p, mstart, mend);
		if (result)
			return result;
	}
#endif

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
#if LINUX_VERSION_CODE < KERNEL_VERSION(4, 14, 0)
	int save_ftrace_enabled;
#endif

#ifdef CONFIG_KEXEC_JUMP
	if (image->preserve_context)
		save_processor_state();
#endif

#if LINUX_VERSION_CODE < KERNEL_VERSION(4, 14, 0)
	save_ftrace_enabled = __ftrace_enabled_save();
#endif

	local_irq_disable();
	hw_breakpoint_disable();

#ifdef CONFIG_X86_IO_APIC
	if (image->preserve_context && disable_io_apic_ptr)
		disable_io_apic_ptr();
#endif

	control_page = kexec_control_page(image);
	memcpy(control_page, relocate_kernel, KEXEC_CONTROL_CODE_MAX_SIZE);

	page_list[PA_CONTROL_PAGE] = virt_to_phys(control_page);
	page_list[VA_CONTROL_PAGE] = (unsigned long)control_page;
	page_list[PA_TABLE_PAGE] =
		(unsigned long)__pa(page_address(image->control_code_page));
	page_list[PA_SWAP_PAGE] = page_to_pfn(image->swap_page) << PAGE_SHIFT;

	load_segments();
	set_gdt(phys_to_virt(0), 0);
	set_idt(phys_to_virt(0), 0);

	{
		unsigned long (*relocate)(unsigned long, unsigned long, unsigned long,
					  unsigned int, unsigned int) =
			(typeof(relocate))control_page;
		image->start = relocate((unsigned long)image->head,
					(unsigned long)page_list,
					image->start,
					image->preserve_context ? 1 : 0,
					kexec_x86_sme_active() ? 1 : 0);
	}

#ifdef CONFIG_KEXEC_JUMP
	if (image->preserve_context)
		restore_processor_state();
#endif

#if LINUX_VERSION_CODE < KERNEL_VERSION(4, 14, 0)
	__ftrace_enabled_restore(save_ftrace_enabled);
#endif
}

int arch_kexec_post_alloc_pages(void *vaddr, unsigned int pages, gfp_t gfp)
{
#if LINUX_VERSION_CODE >= KERNEL_VERSION(4, 14, 0)
	if (kexec_x86_sme_active())
		return set_memory_decrypted((unsigned long)vaddr, pages);
#endif
	(void)vaddr; (void)pages; (void)gfp;
	return 0;
}

void arch_kexec_pre_free_pages(void *vaddr, unsigned int pages)
{
#if LINUX_VERSION_CODE >= KERNEL_VERSION(4, 14, 0)
	if (kexec_x86_sme_active())
		set_memory_encrypted((unsigned long)vaddr, pages);
#endif
	(void)vaddr; (void)pages;
}

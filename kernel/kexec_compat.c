/*
 * Arch-generic compatibility layer for enabling kexec as loadable kernel
 * module.
 *
 * Copyright (C) 2021 Fabian Mastenbroek.
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation; either version 2 of the License, or
 * (at your option) any later version.
 */

#define pr_fmt(fmt) "kexec_mod: " fmt

#include <linux/version.h>
#include <linux/mm_types.h>
#include <linux/gfp.h>
#include <linux/kallsyms.h>
#include <linux/numa.h>
#include <linux/slab.h>
#include <linux/mm.h>
#include <linux/fs.h>
#include <linux/string.h>
#include <uapi/linux/sysinfo.h>
#include <asm/preempt.h>
#include <asm/uaccess.h>

#include "kexec_compat.h"

/* Linux >= 5.7 unexports kallsyms_lookup_name(). We try multiple resolution
 * strategies: kallsyms_on_each_symbol (when available), kprobes, then a
 * /proc/kallsyms scan. */


#undef preempt_count_add
#undef preempt_count_sub

/* These kernel symbols need to be dynamically resolved at runtime
 * using kallsym due to them not being exposed to kernel modules */
static void (*machine_shutdown_ptr)(void);
static void (*kernel_restart_prepare_ptr)(char*);
static void (*migrate_to_reboot_cpu_ptr)(void);
static void (*cpu_hotplug_enable_ptr)(void);
static struct page *(*alloc_pages_ptr)(gfp_t gfp, unsigned int order);
static struct page *(*alloc_pages_current_ptr)(gfp_t gfp, unsigned int order);
static struct page *(*__alloc_pages_nodemask_ptr)(gfp_t gfp_mask,
		unsigned int order, int preferred_nid, nodemask_t *nodemask);
static struct page *(*__alloc_pages_ptr)(gfp_t gfp,
		unsigned int order, int preferred_nid, nodemask_t *nodemask);
static void (*preempt_count_add_ptr)(int val);
static void (*preempt_count_sub_ptr)(int val);
static void (*si_meminfo_ptr)(struct sysinfo *val);
#if LINUX_VERSION_CODE >= KERNEL_VERSION(5, 0, 0)
static atomic_long_t *totalram_pages_ptr;
#else
static unsigned long *totalram_pages_ptr;
#endif
static unsigned long (*kallsyms_lookup_name_ptr)(const char *name);

/* Parse /proc/kallsyms to resolve symbols without hard references to
 * kallsyms_lookup_name/kallsyms_on_each_symbol/kprobes (often unavailable or
 * unexported on ChromeOS kernels). */
static unsigned long kexec_lookup_name_proc(const char *name)
{
	struct file *f;
	char *buf;
	loff_t pos = 0;
	ssize_t n;
	unsigned long addr = 0;
	size_t namelen = strlen(name);

	buf = kmalloc(4096, GFP_KERNEL);
	if (!buf)
		return 0;

	f = filp_open("/proc/kallsyms", O_RDONLY, 0);
	if (IS_ERR(f)) {
		kfree(buf);
		return 0;
	}

	{
		char line[256];
		int line_len = 0;

		while ((n = kernel_read(f, buf, 4096, &pos)) > 0) {
			ssize_t i;
			for (i = 0; i < n; i++) {
				char c = buf[i];
				if (c == '\n' || line_len >= (int)sizeof(line) - 1) {
					unsigned long a;
					char type;
					char symname[256];

					line[line_len] = '\0';
					if (sscanf(line, "%lx %c %255s", &a, &type, symname) == 3) {
						if (strlen(symname) == namelen &&
						    strncmp(symname, name, namelen) == 0) {
							addr = a;
							goto done;
						}
					}
					line_len = 0;
				} else {
					line[line_len++] = c;
				}
			}
		}
	}

done:
	filp_close(f, NULL);
	kfree(buf);
	return addr;
}

void machine_shutdown(void)
{
	machine_shutdown_ptr();
}

void kernel_restart_prepare(char *cmd)
{
	kernel_restart_prepare_ptr(cmd);
}

void migrate_to_reboot_cpu(void)
{
	migrate_to_reboot_cpu_ptr();
}

void cpu_hotplug_enable(void)
{
	cpu_hotplug_enable_ptr();
}

void preempt_count_add(int val)
{
	if (preempt_count_add_ptr && preempt_count_add_ptr != preempt_count_add) {
		preempt_count_add_ptr(val);
		return;
	}

	__preempt_count_add(val);
}

void preempt_count_sub(int val)
{
	if (preempt_count_sub_ptr && preempt_count_sub_ptr != preempt_count_sub) {
		preempt_count_sub_ptr(val);
		return;
	}

	__preempt_count_sub(val);
}

struct page *alloc_pages_current(gfp_t gfp, unsigned int order)
{
	if (alloc_pages_ptr)
		return alloc_pages_ptr(gfp, order);

	if (alloc_pages_current_ptr && alloc_pages_current_ptr != alloc_pages_current)
		return alloc_pages_current_ptr(gfp, order);

	/* Linux 5.13+ renamed __alloc_pages_nodemask() to __alloc_pages(). */
	if (__alloc_pages_ptr)
		return __alloc_pages_ptr(gfp, order, NUMA_NO_NODE, NULL);

	if (__alloc_pages_nodemask_ptr)
		return __alloc_pages_nodemask_ptr(gfp, order, NUMA_NO_NODE, NULL);

	return NULL;
}

unsigned long kexec_compat_totalram_pages(void)
{
	if (si_meminfo_ptr) {
		struct sysinfo info;

		si_meminfo_ptr(&info);
		return info.totalram;
	}

#if LINUX_VERSION_CODE >= KERNEL_VERSION(5, 0, 0)
	if (totalram_pages_ptr)
		return atomic_long_read(totalram_pages_ptr);
#else
	if (totalram_pages_ptr)
		return *totalram_pages_ptr;
#endif

	return ULONG_MAX;
}

static void *ksym(const char *name)
{
	unsigned long addr;

	if (kallsyms_lookup_name_ptr) {
		addr = kallsyms_lookup_name_ptr(name);
		if (addr)
			return (void *)addr;
	}

	addr = kexec_lookup_name_proc(name);
	return (void *)addr;
}

static int require_ksym(const char *name, void **ptr)
{
	*ptr = ksym(name);
	if (!*ptr) {
		pr_err("missing kernel symbol: %s\n", name);
		return -ENOENT;
	}

	return 0;
}

void *kexec_ksym(const char *name)
{
	return ksym(name);
}

int kexec_compat_load(void)
{
	/* Resolve kallsyms_lookup_name from /proc/kallsyms to avoid hard
	 * dependencies on unexported/kprobe-only symbol lookup helpers. */
	kallsyms_lookup_name_ptr = (void *)kexec_lookup_name_proc("kallsyms_lookup_name");

	if (!kallsyms_lookup_name_ptr)
		pr_warn("kallsyms_lookup_name not found; falling back to /proc/kallsyms per-symbol lookups\n");

	if (require_ksym("machine_shutdown", (void **)&machine_shutdown_ptr) ||
	    require_ksym("migrate_to_reboot_cpu", (void **)&migrate_to_reboot_cpu_ptr) ||
	    require_ksym("kernel_restart_prepare", (void **)&kernel_restart_prepare_ptr) ||
	    require_ksym("cpu_hotplug_enable", (void **)&cpu_hotplug_enable_ptr))
		return -ENOENT;

	alloc_pages_ptr = ksym("alloc_pages");
	alloc_pages_current_ptr = ksym("alloc_pages_current");
	__alloc_pages_nodemask_ptr = ksym("__alloc_pages_nodemask");
	__alloc_pages_ptr = ksym("__alloc_pages");
	preempt_count_add_ptr = ksym("preempt_count_add");
	preempt_count_sub_ptr = ksym("preempt_count_sub");
	si_meminfo_ptr = ksym("si_meminfo");
#if LINUX_VERSION_CODE >= KERNEL_VERSION(5, 0, 0)
	totalram_pages_ptr = ksym("_totalram_pages");
#else
	totalram_pages_ptr = ksym("totalram_pages");
#endif
	if (!si_meminfo_ptr && !totalram_pages_ptr)
		pr_warn("missing RAM-page symbols; disabling RAM-size sanity cap\n");

	return 0;
}

void kexec_compat_unload(void)
{}

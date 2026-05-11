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
#include <linux/kexec.h>
#include <linux/kallsyms.h>
#if LINUX_VERSION_CODE >= KERNEL_VERSION(5, 7, 0)
#include <linux/kprobes.h>
#endif
#include <linux/numa.h>
#include <linux/slab.h>
#include <uapi/linux/sysinfo.h>
#include <asm/preempt.h>
#include <asm/uaccess.h>

#include "kexec_compat.h"

#if LINUX_VERSION_CODE >= KERNEL_VERSION(5, 7, 0) && !defined(CONFIG_KPROBES)
#error "CONFIG_KPROBES is required to resolve kallsyms_lookup_name on this kernel"
#endif

#undef preempt_count_add
#undef preempt_count_sub

/* These kernel symbols need to be dynamically resolved at runtime
 * using kallsym due to them not being exposed to kernel modules */
static void (*machine_shutdown_ptr)(void);
static void (*kernel_restart_prepare_ptr)(char*);
static void (*migrate_to_reboot_cpu_ptr)(void);
static void (*cpu_hotplug_enable_ptr)(void);
static struct page *(*alloc_pages_current_ptr)(gfp_t gfp, unsigned int order);
static struct page *(*__alloc_pages_nodemask_ptr)(gfp_t gfp_mask,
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
	if (alloc_pages_current_ptr && alloc_pages_current_ptr != alloc_pages_current)
		return alloc_pages_current_ptr(gfp, order);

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
	return kallsyms_lookup_name_ptr ? (void *)kallsyms_lookup_name_ptr(name) : NULL;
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
#if LINUX_VERSION_CODE >= KERNEL_VERSION(5, 7, 0)
	struct kprobe kp = {
		.symbol_name = "kallsyms_lookup_name",
	};
	int ret;

#if !defined(CONFIG_KPROBES)
	pr_err("CONFIG_KPROBES is required to resolve kallsyms_lookup_name on this kernel\n");
	return -ENOSYS;
#endif
	ret = register_kprobe(&kp);
	if (ret) {
		pr_err("register_kprobe(kallsyms_lookup_name) failed: %d\n", ret);
		return ret;
	}
	kallsyms_lookup_name_ptr = (void *)kp.addr;
	unregister_kprobe(&kp);
#else
	kallsyms_lookup_name_ptr = kallsyms_lookup_name;
#endif
	if (!kallsyms_lookup_name_ptr)
		return -ENOENT;

	if (require_ksym("machine_shutdown", (void **)&machine_shutdown_ptr) ||
	    require_ksym("migrate_to_reboot_cpu", (void **)&migrate_to_reboot_cpu_ptr) ||
	    require_ksym("kernel_restart_prepare", (void **)&kernel_restart_prepare_ptr) ||
	    require_ksym("cpu_hotplug_enable", (void **)&cpu_hotplug_enable_ptr))
		return -ENOENT;

	alloc_pages_current_ptr = ksym("alloc_pages_current");
	__alloc_pages_nodemask_ptr = ksym("__alloc_pages_nodemask");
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

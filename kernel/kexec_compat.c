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
#include <linux/numa.h>
#include <linux/slab.h>
#include <asm/preempt.h>
#include <asm/uaccess.h>

#include "kexec_compat.h"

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

static void *ksym(const char *name)
{
	return (void *)kallsyms_lookup_name(name);
}

void *kexec_ksym(const char *name)
{
	return ksym(name);
}

int kexec_compat_load()
{
	if (!(machine_shutdown_ptr = ksym("machine_shutdown"))
	    || !(migrate_to_reboot_cpu_ptr = ksym("migrate_to_reboot_cpu"))
	    || !(kernel_restart_prepare_ptr = ksym("kernel_restart_prepare"))
	    || !(cpu_hotplug_enable_ptr = ksym("cpu_hotplug_enable")))
		return -ENOENT;

	alloc_pages_current_ptr = ksym("alloc_pages_current");
	__alloc_pages_nodemask_ptr = ksym("__alloc_pages_nodemask");
	preempt_count_add_ptr = ksym("preempt_count_add");
	preempt_count_sub_ptr = ksym("preempt_count_sub");

	return 0;
}

void kexec_compat_unload(void)
{}

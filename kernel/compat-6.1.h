/* SPDX-License-Identifier: GPL-2.0 */
#ifndef KEXEC_MOD_COMPAT_6_1_H
#define KEXEC_MOD_COMPAT_6_1_H

/* Avoid direct imports of debug/static-call helpers that are not exported. */
#undef CONFIG_DEBUG_ATOMIC_SLEEP
#undef CONFIG_PREEMPT_DYNAMIC

#include <linux/version.h>

#if LINUX_VERSION_CODE < KERNEL_VERSION(6, 1, 0) || \
	LINUX_VERSION_CODE >= KERNEL_VERSION(6, 2, 0)
#error "KERNEL_COMPAT=6.1 requires a Linux 6.1 kernel"
#endif

#endif /* KEXEC_MOD_COMPAT_6_1_H */

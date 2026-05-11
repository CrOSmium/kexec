/* SPDX-License-Identifier: GPL-2.0 */
#ifndef KEXEC_MOD_COMPAT_5_15_H
#define KEXEC_MOD_COMPAT_5_15_H

/* Avoid direct imports of debug/static-call helpers that are not exported. */
#undef CONFIG_DEBUG_ATOMIC_SLEEP
#undef CONFIG_PREEMPT_DYNAMIC

#include <linux/version.h>

#if LINUX_VERSION_CODE < KERNEL_VERSION(5, 15, 0) || \
	LINUX_VERSION_CODE >= KERNEL_VERSION(5, 16, 0)
#error "KERNEL_COMPAT=5.15 requires a Linux 5.15 kernel"
#endif

#endif /* KEXEC_MOD_COMPAT_5_15_H */

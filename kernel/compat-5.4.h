/* SPDX-License-Identifier: GPL-2.0 */
#ifndef KEXEC_MOD_COMPAT_5_4_H
#define KEXEC_MOD_COMPAT_5_4_H

/* Avoid direct imports of debug helpers that are not exported. */
#undef CONFIG_DEBUG_ATOMIC_SLEEP

#include <linux/version.h>

#if LINUX_VERSION_CODE < KERNEL_VERSION(5, 4, 0) || \
	LINUX_VERSION_CODE >= KERNEL_VERSION(5, 5, 0)
#error "KERNEL_COMPAT=5.4 requires a Linux 5.4 kernel"
#endif

#endif /* KEXEC_MOD_COMPAT_5_4_H */

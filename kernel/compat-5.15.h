/* SPDX-License-Identifier: GPL-2.0 */
#ifndef KEXEC_MOD_COMPAT_5_15_H
#define KEXEC_MOD_COMPAT_5_15_H

/* Avoid direct imports of debug/static-call helpers that are not exported. */
#undef CONFIG_DEBUG_ATOMIC_SLEEP
#undef CONFIG_PREEMPT_DYNAMIC

#endif /* KEXEC_MOD_COMPAT_5_15_H */

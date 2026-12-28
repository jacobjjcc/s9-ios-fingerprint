/* SPDX-License-Identifier: MIT-0 */
/*
 * The panel is about to wake (hakios.s6e3ha8.c, before its sleep-out): the fingerprint reader (hakios.exynos_tee.c) is prepared
 * while the panel wakes, if the phone is locked.
 */
#ifndef HAKIOS_DARK_H
#define HAKIOS_DARK_H

#include <stdbool.h>

void hakios_exynos_finger_lit(void);
bool hakios_panel_asleep(void);         /* from the panel's sleep-in until its sleep-out is over */

#endif

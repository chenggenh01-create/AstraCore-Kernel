/* SPDX-License-Identifier: GPL-2.0 */
#ifndef CAMELLIA_HVDCP_H
#define CAMELLIA_HVDCP_H
#include <linux/types.h>

struct power_supply;
bool mt6360_camellia_hvdcp(struct power_supply *psy);

#endif

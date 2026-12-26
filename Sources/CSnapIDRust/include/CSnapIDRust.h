#pragma once
#include <stdint.h>
#include "cache.h"
#include "nef.h"
#include "save.h"
#include "scan.h"
#include "xmp.h"

#define SID_ABI_VERSION 1u
uint32_t sid_abi_version(void);

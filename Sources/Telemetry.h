#pragma once
#include <stdint.h>
#include <stddef.h>
typedef struct { double cpuC; int probes; int fanCount; double rpm; } FansAndThermals;
FansAndThermals readCooling(void);
void closeCooling(void);
typedef struct { uint64_t rx,tx; uint32_t idx; } LinkBytes;
int readLinks(LinkBytes *links, int capacity);
typedef struct { uint64_t compressed, swapped, swapOut; int pressure; } MemoryDetails;
MemoryDetails readMemoryDetails(void);
typedef void (*ProcessSink)(void *,int32_t,int32_t,uint64_t,uint64_t,uint64_t,const char*);
void userProcesses(void *context,ProcessSink sink);

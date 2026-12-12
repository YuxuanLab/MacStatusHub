#include "Telemetry.h"
#include <IOKit/IOKitLib.h>
#include <string.h>
#include <math.h>

// SMC user-client ABI. Only the key info and read bytes commands are used.
typedef struct {
    uint32_t key;
    struct { uint8_t major, minor, build, pad; uint16_t release; } version;
    struct { uint16_t version, length; uint32_t cpu, gpu, memory; } limits;
    struct { uint32_t size, type; uint8_t attr; } info;
    uint8_t result, status, op;
    uint32_t data;
    uint8_t bytes[32];
} Payload;
_Static_assert(sizeof(Payload)==80 && offsetof(Payload, bytes)==48, "Invalid SMC ABI");
static io_connect_t handle;
static uint32_t keyNumber(const char key[4]) {
    return ((uint32_t)key[0]<<24)|((uint32_t)key[1]<<16)|((uint32_t)key[2]<<8)|key[3];
}
static int smcOpenRead(void) {
    if(handle) return 1;
    io_service_t driver=IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching("AppleSMC"));
    if (!driver) return 0;
    kern_return_t result=IOServiceOpen(driver,mach_task_self(),0,&handle);
    IOObjectRelease(driver);
    if(result != KERN_SUCCESS) {handle=0;return 0;}
    return 1;
}
void closeCooling(void) {
    if(handle) IOServiceClose(handle);
    handle=0;
}
static int readReply(Payload *in,Payload *out) {
    if(!handle || (in->op!=9 && in->op!=5))return 0;
    size_t n=sizeof(*out);
    kern_return_t rc=IOConnectCallStructMethod(handle,2,in,sizeof(*in),out,&n);
    return rc==KERN_SUCCESS && n==sizeof(*out) && !out->result;
}
static double number(const char *key) {
    Payload request={.key=keyNumber(key),.op=9}, meta={0}, answer={0};
    if(!readReply(&request,&meta) || !meta.info.size || meta.info.size>32)return NAN;
    request.info.size=meta.info.size;
    request.op=5;
    if(!readReply(&request,&answer))return NAN;
    const uint8_t *p=answer.bytes;
    const uint32_t type=meta.info.type;
    if(type==keyNumber("flt ")&&meta.info.size==4){float f;memcpy(&f,p,4);return f;}
    if(type==keyNumber("ui8 ")&&meta.info.size==1)return p[0];
    if(type==keyNumber("ui16")&&meta.info.size==2)return p[0]*256+p[1];
    if(type==keyNumber("fpe2")&&meta.info.size==2)return (p[0]*256+p[1])/4.0;
    if(type==keyNumber("sp78")&&meta.info.size==2)return (int8_t)p[0]+p[1]/256.0;
    return NAN;
}
// M2 CPU die sensors. Zero RPM is valid. No temperature or speed is synthesized.
FansAndThermals readCooling(void) {
    FansAndThermals c={NAN,0,-1,NAN};
    if(!smcOpenRead())return c;
    static const char *cpu[]={"Tp01","Tp05","Tp09","Tp0D","Tp0X","Tp0b","Tp0f","Tp0j","Tp1h","Tp1t","Tp1p","Tp1l"};
    double sum=0;
    for(size_t i=0;i<sizeof(cpu)/sizeof(*cpu);++i){
        double val=number(cpu[i]);
        if(isfinite(val) && val>2 && val<130){sum+=val;c.probes++;}
    }
    if(c.probes)c.cpuC=sum/c.probes;
    double count=number("FNum");
    if(isfinite(count) && count>=0 && count<=8)c.fanCount=(int)count;
    double rpm=number("F0Ac");
    if(isfinite(rpm) && rpm>=0 && rpm<20000 && c.fanCount!=0)c.rpm=rpm;
    if(!c.probes&&!isfinite(c.rpm))closeCooling();
    return c;
}

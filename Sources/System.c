#include "Telemetry.h"
#include <sys/types.h>
#include <sys/sysctl.h>
#include <sys/resource.h>
#include <net/if.h>
#include <net/if_dl.h>
#include <net/route.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <libproc.h>
#include <unistd.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

// Count 64-bit en* link counters only, never loopback, relay, VPN or bridge bytes.
int readLinks(LinkBytes *links, int capacity) {
    int mib[6]={CTL_NET,PF_ROUTE,0,0,NET_RT_IFLIST2,0};
    size_t n=0;
    if(sysctl(mib,6,NULL,&n,NULL,0)||!n||n>4*1024*1024)return -1;
    n+=4096;
    unsigned char *buf=malloc(n);
    if(!buf)return -1;
    if(sysctl(mib,6,buf,&n,NULL,0)){free(buf);return -1;}
    int count=0;
    for(size_t i=0;i+4<=n&&count<capacity;){
        struct if_msghdr2 *m=(void*)(buf+i);
        if(!m->ifm_msglen||i+m->ifm_msglen>n)break;
        if(m->ifm_type==RTM_IFINFO2&&m->ifm_msglen>=sizeof(*m)&&
            (m->ifm_flags&(IFF_UP|IFF_RUNNING))==(IFF_UP|IFF_RUNNING)){
            // The interface name is already in the routing message. if_indextoname()
            // would retrieve the entire list again for every interface on this Mac.
            if((m->ifm_addrs & RTA_IFP) && m->ifm_msglen>=sizeof(*m)+offsetof(struct sockaddr_dl,sdl_data)+3) {
                const struct sockaddr_dl *dl=(void*)(m+1);
                const char *name=dl->sdl_data;
                if(dl->sdl_nlen>=3 && name[0]=='e' && name[1]=='n' && name[2]>='0' && name[2]<='9')
                    links[count++]=(LinkBytes){m->ifm_data.ifi_ibytes,m->ifm_data.ifi_obytes,m->ifm_index};
            }
        }
        i+=m->ifm_msglen;
    }
    free(buf);return count;
}

MemoryDetails readMemoryDetails(void) {
    MemoryDetails m={UINT64_MAX,UINT64_MAX,UINT64_MAX,-1};
    vm_statistics64_data_t info={0};
    mach_msg_type_number_t n=HOST_VM_INFO64_COUNT;
    mach_port_t host=mach_host_self();
    if(host_statistics64(host,HOST_VM_INFO64,(host_info64_t)&info,&n)==KERN_SUCCESS){
        m.compressed=(uint64_t)info.compressor_page_count*vm_page_size;
        m.swapOut=(uint64_t)info.swapouts*vm_page_size;
    }
    mach_port_deallocate(mach_task_self(),host);
    struct xsw_usage swap={0};size_t size=sizeof(swap);
    if(!sysctlbyname("vm.swapusage",&swap,&size,NULL,0))m.swapped=swap.xsu_used;
    size=sizeof(m.pressure);
    if(sysctlbyname("kern.memorystatus_vm_pressure_level",&m.pressure,&size,NULL,0))m.pressure=-1;
    return m;
}

// Foreground detail view only. No arguments, environment, document or window names.
void userProcesses(void *context,ProcessSink sink) {
    int listSize=proc_listallpids(NULL,0);
    if(listSize<=0||listSize>100000)return;
    int capacity=listSize+256;
    pid_t *pids=calloc(capacity,sizeof(pid_t));if(!pids)return;
    int n=proc_listallpids(pids,capacity*(int)sizeof(pid_t));
    mach_timebase_info_data_t t={0};mach_timebase_info(&t);
    for(int i=0;i<n&&i<capacity;i++){
        pid_t p=pids[i];
        struct proc_bsdinfo bsd={0};struct rusage_info_v2 ri={0};
        if(p<=0 || proc_pidinfo(p,PROC_PIDTBSDINFO,0,&bsd,sizeof(bsd))!=(int)sizeof(bsd)
           || bsd.pbi_uid!=getuid() || proc_pid_rusage(p,RUSAGE_INFO_V2,(rusage_info_t*)&ri))continue;
        char path[PROC_PIDPATHINFO_MAXSIZE]={0};
        if(proc_pidpath(p,path,sizeof(path))<=0)strlcpy(path,bsd.pbi_name,sizeof(path));
        uint64_t cpu=(uint64_t)((double)(ri.ri_user_time+ri.ri_system_time)*t.numer/t.denom);
        sink(context,p,(int)bsd.pbi_ppid,ri.ri_proc_start_abstime,ri.ri_phys_footprint,cpu,path);
    }
    free(pids);
}

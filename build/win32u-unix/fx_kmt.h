/* QueryAdapterInfo v1 for BCD's NGX virtual adapter. Off for every other
 * device. Only return strings/values this Wine instance already publishes,
 * never forward an arbitrary registry path to the host or to another game. */
struct bcd_registry_query {
    UINT type, flags;
    WCHAR key[260];
    UINT value_type, index, returned, result;
};
_Static_assert(sizeof(struct bcd_registry_query)==544, "unexpected WDK layout");

static int bcd_registry_shape(void *data, UINT size, const struct madeira_kmt_identity *id,
                              NTSTATUS *status, const char *route)
{
    const char *text=NULL;
    WCHAR word[132];
    struct bcd_registry_query q;
    char key[261];
    UINT i, count, value=0, required=0, result=0;
    const void *source=word;
    if (!route || (strcmp(route,"ngx") && strcmp(route,"dual")) ||
        !id || id->vendor!=0x10de || id->device!=0x2684) return 0;
    if (!data || size<sizeof q+8) { *status=STATUS_INVALID_PARAMETER;return 1; }
    memcpy(&q,data,sizeof q);
    key[0]='\0';
    if (q.type<2) {
        for (i=0;i<260 && q.key[i] && q.key[i]<127 && q.key[i]>=32;i++) key[i]=(char)q.key[i];
        if (i==260 || q.key[i]) return 0;
        key[i]='\0';
    }
    if (q.type==2 && q.value_type==0 && !q.index && !q.flags)
        text="C:\\Windows\\System32";
    /* D3DDDI_QUERYREGISTRY_SERVICEKEY asks for the provider directory
     * relative to the display miniport service. The D3D12 SDK checks this
     * path before the older global NGXCore/FullPath registry entry. */
    const int service_string=q.type==0 && q.value_type==1 && !q.index && !q.flags;
    const int parameters=service_string && !strcasecmp(key,"Parameters\\NGXCore\\NGXPath");
    if (parameters || (service_string && !strcasecmp(key,"NGXCore\\NGXPath")))
        text="C:\\Windows\\System32";
    if (q.type==1 && q.value_type==1 && !q.index && !q.flags) {
        if (!strcasecmp(key,"DriverVersion")) text=id->driver_version;
        if (!strcasecmp(key,"DriverDesc") || !strcasecmp(key,"HardwareInformation.AdapterString")) text=id->name;
        if (!strcasecmp(key,"ProviderName")) text="NVIDIA";
    }
    if (q.type==0 && q.value_type==4 && !q.index && !q.flags &&
        !strcasecmp(key,"{41FCC608-8496-4DEF-B43E-7D9BD675A6FF}")) {
        /* Matches DXMT's InitializeVendorExtensionNV registry entry. */
        source=&value;value=1;required=sizeof value;
    }
    if (text) {
        for (i=0;i+1<sizeof(word)/sizeof(word[0]) && text[i];i++) word[i]=(unsigned char)text[i];
        if (text[i]) return 0;
        word[i]=0;
        required=(i+1)*sizeof(WCHAR);
    }
#ifdef BCD_FX_DIAGNOSTICS
    {
        static unsigned int records;
        if (__atomic_fetch_add(&records,1,__ATOMIC_RELAXED)<12) {
            /* This log never includes registry data, paths or player information. */
            const char *label=q.type==2 ? "driverstore":q.type==3 ? "driverimage":
                !strcasecmp(key,"VulkanDriverName") ? "vulkan":
                !strcasecmp(key,"OpenCLDriverName") ? "opencl":
                !strncasecmp(key,"NGX",3) ? "ngx":!strncasecmp(key,"NV",2) ? "nv":
                !strncasecmp(key,"UserModeDriver",14) ? "umd":required?"known":"other";
            dprintf(2,"[fx-query] kind=%u %s type=%u flags=%x idx=%u size=%u result=%u\n",
                    q.type,label,q.value_type,q.flags,q.index,size,required);
        }
    }
#endif
    if (!required) return 0;
    count=size-sizeof q;
    if (count<required) result=1; /* D3DDDI_QUERYREGISTRY_STATUS_BUFFER_OVERFLOW */
    else memcpy((unsigned char *)data+sizeof q,source,required);
    memcpy((unsigned char *)data+offsetof(struct bcd_registry_query,returned),&required,sizeof(required));
    memcpy((unsigned char *)data+offsetof(struct bcd_registry_query,result),&result,sizeof(result));
    *status=STATUS_SUCCESS;
    if (parameters && !result) {
        static unsigned int reported;
        if (!__atomic_exchange_n(&reported,1,__ATOMIC_RELAXED))
            dprintf(2,"[fx-path] NGX service parameters supplied\n");
    }
    return 1;
}

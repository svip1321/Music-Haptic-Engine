#include "HapticEngineORT.h"
#include <onnxruntime/onnxruntime_c_api.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

struct HapticEngineORTSession {
    const OrtApi *a;
    OrtEnv *env;
    OrtMemoryInfo *memory;
    OrtSession *session;
};

static int ok(const OrtApi *a, OrtStatus *s) {
    if (!s) return 1;
    a->ReleaseStatus(s);
    return 0;
}
void haptic_engine_ort_close(HapticEngineORTSession *s) {
    if (!s) return;
    if (s->session) s->a->ReleaseSession(s->session);
    if (s->memory) s->a->ReleaseMemoryInfo(s->memory);
    if (s->env) s->a->ReleaseEnv(s->env);
    free(s);
}
HapticEngineORTSession *haptic_engine_ort_open(const char *path) {
    const OrtApiBase *base=OrtGetApiBase();
    const OrtApi *a=base?base->GetApi(ORT_API_VERSION):NULL;
    if (!a || !path) return NULL;
    HapticEngineORTSession *s=calloc(1,sizeof(*s));
    if (!s) return NULL;
    s->a=a;
    OrtSessionOptions *options=NULL;
    int ready=ok(a,a->CreateEnv(ORT_LOGGING_LEVEL_ERROR,"Music",&s->env))
        && ok(a,a->CreateCpuMemoryInfo(OrtArenaAllocator,OrtMemTypeDefault,&s->memory))
        && ok(a,a->CreateSessionOptions(&options))
        && ok(a,a->SetIntraOpNumThreads(options,2))
        && ok(a,a->AddSessionConfigEntry(options,"session.intra_op.allow_spinning","0"))
        && ok(a,a->SetSessionGraphOptimizationLevel(options,ORT_ENABLE_EXTENDED))
        && ok(a,a->CreateSession(s->env,path,options,&s->session));
    if (options) a->ReleaseSessionOptions(options);
    if (!ready) { haptic_engine_ort_close(s); return NULL; }
    return s;
}
static int tensor(HapticEngineORTSession *s, void *data, size_t bytes, const int64_t *shape, size_t rank,
                  ONNXTensorElementDataType type, OrtValue **v) {
    return ok(s->a,s->a->CreateTensorWithDataAsOrtValue(s->memory,data,bytes,shape,rank,type,v));
}
static int copy_output(HapticEngineORTSession *s, OrtValue *v, const int64_t *expected, size_t rank, size_t length, float *dest) {
    if (!v || !dest || rank>4 || length>SIZE_MAX/sizeof(float)) return 0;
    const OrtApi *a=s->a;
    OrtTensorTypeAndShapeInfo *info=NULL;
    ONNXTensorElementDataType type;
    size_t count=0, actual_rank=0;
    int64_t dims[4];
    void *ptr=NULL;
    int pass=ok(a,a->GetTensorTypeAndShape(v,&info))
        && ok(a,a->GetTensorElementType(info,&type)) && type==ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT
        && ok(a,a->GetDimensionsCount(info,&actual_rank)) && actual_rank==rank
        && ok(a,a->GetDimensions(info,dims,rank))
        && memcmp(dims,expected,rank*sizeof(int64_t))==0
        && ok(a,a->GetTensorShapeElementCount(info,&count)) && count==length
        && ok(a,a->GetTensorMutableData(v,&ptr)) && ptr;
    if (pass) memcpy(dest,ptr,length*sizeof(float));
    if (info) a->ReleaseTensorTypeAndShapeInfo(info);
    return pass;
}
static void release_values(const OrtApi*a, OrtValue **vs, size_t n) {
    for(size_t i=0;i<n;i++) if(vs[i]) a->ReleaseValue(vs[i]);
}
static int run_uvr(HapticEngineORTSession *s,float *input,size_t count,float *output,int64_t bins) {
    if (!s || !input || !output || count!=4u*(size_t)bins*256u) return 0;
    const int64_t shape[]={1,4,bins,256};
    const char *names[]={"input"}, *outputs[]={"output"};
    OrtValue *ivs[]={NULL}, *ovs[]={NULL};
    int pass=tensor(s,input,count*sizeof(float),shape,4,ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT,&ivs[0])
        && ok(s->a,s->a->Run(s->session,NULL,names,(const OrtValue* const*)ivs,1,outputs,1,ovs))
        && copy_output(s,ovs[0],shape,4,count,output);
    release_values(s->a,ivs,1); release_values(s->a,ovs,1);
    return pass;
}
int haptic_engine_ort_uvr(HapticEngineORTSession *s,float *input,size_t count,float *output) {
    return run_uvr(s,input,count,output,2048);
}
int haptic_engine_ort_kim_vocal2(HapticEngineORTSession *s,float *input,size_t count,float *output) {
    return run_uvr(s,input,count,output,3072);
}
int haptic_engine_ort_kim_vocal2_error(HapticEngineORTSession *s,float *input,size_t count,float *output) {
    if (!s || !input || !output || count!=4u*3072u*256u) return -1;
    const int64_t shape[]={1,4,3072,256};
    const char *names[]={"input"}, *outputs[]={"output"};
    OrtValue *ivs[]={NULL}, *ovs[]={NULL};
    const OrtApi *a=s->a;
    int code=0;
    OrtStatus *status=a->CreateTensorWithDataAsOrtValue(s->memory,input,count*sizeof(float),
                        shape,4,ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT,&ivs[0]);
    if (!status) status=a->Run(s->session,NULL,names,(const OrtValue* const*)ivs,1,outputs,1,ovs);
    if (status) {
        code=(int)a->GetErrorCode(status);
        a->ReleaseStatus(status);
        if (!code) code=-3;
    } else if (!copy_output(s,ovs[0],shape,4,count,output)) {
        code=-2;
    }
    release_values(a,ivs,1); release_values(a,ovs,1);
    return code;
}
int haptic_engine_ort_sofa(HapticEngineORTSession *s,float *wave,size_t samples,int64_t frames,
                  int64_t *phones,size_t phone_count,size_t vocab,
                  float *edge_diff,float *edge_prob,float *probs) {
    if (!s || !wave || !phones || !edge_diff || !edge_prob || !probs || samples<2048 || samples>44100*30
        || frames<1 || frames>20000 || phone_count<1 || phone_count>4096 || vocab<1 || vocab>512) return 0;
    const int64_t wave_shape[]={1,(int64_t)samples}, phone_shape[]={1,(int64_t)phone_count};
    const int64_t edge_shape[]={frames}, prob_shape[]={frames,(int64_t)vocab};
    const char *names[]={"waveform","num_frames","ph_seq_id"}, *outputs[]={"edge_diff","edge_prob","ph_prob_log"};
    OrtValue *ivs[]={NULL,NULL,NULL}, *ovs[]={NULL,NULL,NULL};
    int pass=tensor(s,wave,samples*sizeof(float),wave_shape,2,ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT,&ivs[0])
        && tensor(s,&frames,sizeof(frames),NULL,0,ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64,&ivs[1])
        && tensor(s,phones,phone_count*sizeof(int64_t),phone_shape,2,ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64,&ivs[2])
        && ok(s->a,s->a->Run(s->session,NULL,names,(const OrtValue*const*)ivs,3,outputs,3,ovs))
        && copy_output(s,ovs[0],edge_shape,1,(size_t)frames,edge_diff)
        && copy_output(s,ovs[1],edge_shape,1,(size_t)frames,edge_prob)
        && copy_output(s,ovs[2],prob_shape,2,(size_t)frames*vocab,probs);
    release_values(s->a,ivs,3); release_values(s->a,ovs,3);
    return pass;
}


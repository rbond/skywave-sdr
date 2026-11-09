#include "HDBridge.h"
#include "../Vendor/nrsc5/include/nrsc5.h"
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
struct skywave_hd {
    void *library;
    nrsc5_t *decoder;
    skywave_hd_callback callback;
    skywave_hd_image_callback image_callback;
    void *opaque;
    void (*close)(nrsc5_t *);
    int (*feed)(nrsc5_t *, const uint8_t *, unsigned int);
};
static void event(const nrsc5_event_t *e, void *opaque) {
    skywave_hd *r = opaque;
    switch(e->event) {
        case NRSC5_EVENT_SYNC: r->callback(r->opaque,1,0,NULL,NULL,NULL,0,0,0,0); break;
        case NRSC5_EVENT_LOST_SYNC: r->callback(r->opaque,2,0,NULL,NULL,NULL,0,0,0,0); break;
        case NRSC5_EVENT_MER: r->callback(r->opaque,3,0,NULL,NULL,NULL,0,e->mer.lower,e->mer.upper,0); break;
        case NRSC5_EVENT_AUDIO_SERVICE: r->callback(r->opaque,4,e->audio_service.program,NULL,NULL,NULL,0,0,0,e->audio_service.access); break;
        case NRSC5_EVENT_STATION_NAME: r->callback(r->opaque,5,0,e->station_name.name,NULL,NULL,0,0,0,0); break;
        case NRSC5_EVENT_ID3: r->callback(r->opaque,6,e->id3.program,e->id3.title,e->id3.artist,NULL,0,0,0,0); break;
        case NRSC5_EVENT_AUDIO: r->callback(r->opaque,7,e->audio.program,NULL,NULL,e->audio.data,(unsigned int)e->audio.count,0,0,e->audio.flags); break;
        case NRSC5_EVENT_BER: r->callback(r->opaque,8,0,NULL,NULL,NULL,0,e->ber.cber,0,0); break;
        case NRSC5_EVENT_HERE_IMAGE:
            if(r->image_callback) {
                struct tm utc = {0};
                double timestamp = 0;
                if(e->here_image.time_utc) { utc=*e->here_image.time_utc; timestamp=(double)timegm(&utc); }
                skywave_hd_image image={e->here_image.image_type,e->here_image.seq,e->here_image.n1,e->here_image.n2,timestamp,e->here_image.latitude1,e->here_image.longitude1,e->here_image.latitude2,e->here_image.longitude2,e->here_image.name,e->here_image.data,e->here_image.size};
                r->image_callback(r->opaque,&image);
            }
            break;
        default: break;
    }
}
skywave_hd *skywave_hd_open(const char *library, skywave_hd_callback callback, void *opaque, char *error, unsigned int capacity) {
    skywave_hd *r = calloc(1,sizeof(*r));
    if (!r) { snprintf(error,capacity,"Cannot allocate HD decoder"); return NULL; }
    r->library = dlopen(library,RTLD_NOW|RTLD_LOCAL);
    if (!r->library) { snprintf(error,capacity,"%s",dlerror()); free(r); return NULL; }
    int (*open_pipe)(nrsc5_t **) = dlsym(r->library,"nrsc5_open_pipe");
    void (*set_callback)(nrsc5_t *,nrsc5_callback_t,void *) = dlsym(r->library,"nrsc5_set_callback");
    r->close = dlsym(r->library,"nrsc5_close");
    r->feed = dlsym(r->library,"nrsc5_pipe_samples_cu8");
    if (!open_pipe || !set_callback || !r->close || !r->feed) {
        snprintf(error,capacity,"HD decoder library is incompatible"); dlclose(r->library); free(r); return NULL;
    }
    r->callback = callback; r->opaque = opaque;
    if(open_pipe(&r->decoder) != 0) {
        snprintf(error,capacity,"Cannot initialize HD decoder"); dlclose(r->library); free(r); return NULL;
    }
    set_callback(r->decoder,event,r);
    return r;
}
int skywave_hd_feed(skywave_hd *r,const uint8_t *bytes,unsigned int length) { return r->feed(r->decoder,bytes,length); }
void skywave_hd_close(skywave_hd *r) {
    if(r) { r->close(r->decoder); dlclose(r->library); free(r); }
}

void skywave_hd_set_image_callback(skywave_hd *r,skywave_hd_image_callback callback) { if(r) r->image_callback=callback; }

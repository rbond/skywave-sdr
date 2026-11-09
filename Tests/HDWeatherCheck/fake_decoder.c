// Test-only nrsc5 ABI: emits a borrowed image payload to test the real C/Swift bridge.
#include "../../Vendor/nrsc5/include/nrsc5.h"
#include <stdlib.h>
struct nrsc5_t { nrsc5_callback_t callback; void *opaque; };
int nrsc5_open_pipe(nrsc5_t **out) { *out=calloc(1,sizeof(**out)); return *out ? 0:1; }
void nrsc5_set_callback(nrsc5_t *s,nrsc5_callback_t cb,void *opaque) { s->callback=cb; s->opaque=opaque; }
void nrsc5_close(nrsc5_t *s) { free(s); }
int nrsc5_pipe_samples_cu8(nrsc5_t *s,const uint8_t *bytes,unsigned int count) {
    struct tm utc={.tm_year=126,.tm_mon=0,.tm_mday=1,.tm_hour=12};
    nrsc5_event_t event={.event=NRSC5_EVENT_HERE_IMAGE};
    event.here_image.image_type=NRSC5_HERE_IMAGE_WEATHER;
    event.here_image.seq=1; event.here_image.n1=1; event.here_image.n2=1;
    event.here_image.time_utc=&utc;
    event.here_image.latitude1=45; event.here_image.longitude1=-100;
    event.here_image.latitude2=30; event.here_image.longitude2=-80;
    event.here_image.name="WeatherImage_test.png";
    event.here_image.data=bytes; event.here_image.size=count;
    s->callback(&event,s->opaque); return 0;
}

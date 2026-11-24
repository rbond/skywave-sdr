// Compile the production driver with a deterministic USB event backend. No hardware access.
#define libusb_alloc_transfer qa_alloc
#define libusb_free_transfer qa_free
#define libusb_submit_transfer qa_submit
#define libusb_cancel_transfer qa_cancel
#define libusb_handle_events_timeout_completed qa_events
#include "librtlsdr.c"
#include <assert.h>

enum scenario { STOP, UNPLUG, EVENT_ERROR, SUBMIT_ERROR, RESUBMIT_ERROR, LATE_COMPLETION };
static enum scenario scenario;
static struct libusb_transfer *transfers[16];
static int pending[16], cancelling[16], submitted[16];
static int allocated, events, callbacks, delivered, freed, resubmits_after_stop;
static rtlsdr_dev_t *device;

static int index_of(struct libusb_transfer *t) {
    for (int i = 0; i < allocated; ++i) if (transfers[i] == t) return i;
    abort();
}
struct libusb_transfer *qa_alloc(int iso) {
    assert(iso == 0 && allocated < 16);
    struct libusb_transfer *t = calloc(1, sizeof(*t));
    transfers[allocated++] = t;
    return t;
}
void qa_free(struct libusb_transfer *t) {
    int i = index_of(t);
    if (pending[i]) {
        fprintf(stderr, "FAIL: freed transfer %d before its completion (scenario %d, event %d)\n", i, scenario, events);
        exit(1);
    }
    ++freed;
    free(t);
}
int qa_submit(struct libusb_transfer *t) {
    int i = index_of(t);
    assert(!pending[i]);
    ++submitted[i];
    if (scenario == SUBMIT_ERROR && i == 4) return LIBUSB_ERROR_IO;
    if (scenario == RESUBMIT_ERROR && submitted[i] > 1) return LIBUSB_ERROR_IO;
    if (device->async_status != RTLSDR_RUNNING) ++resubmits_after_stop;
    pending[i] = 1;
    return 0;
}
int qa_cancel(struct libusb_transfer *t) {
    int i = index_of(t);
    // Darwin AbortPipe cancels every transfer on the pipe. Subsequent cancel
    // calls can report NOT_FOUND before their queued callbacks are delivered.
    int first = 1;
    for (int j = 0; j < allocated; ++j) if (cancelling[j]) first = 0;
    for (int j = 0; j < allocated; ++j) if (pending[j]) cancelling[j] = 1;
    return first && pending[i] ? 0 : LIBUSB_ERROR_NOT_FOUND;
}
static void complete(int i, enum libusb_transfer_status status) {
    struct libusb_transfer *t = transfers[i];
    pending[i] = 0;
    t->status = status;
    t->actual_length = 512;
    ++callbacks;
    t->callback(t);
}
int qa_events(libusb_context *ctx, struct timeval *tv, int *completed) {
    (void)ctx; (void)tv;
    assert(++events < 200);
    if (completed && *completed) return 0;
    if (events == 1) {
        if (scenario == EVENT_ERROR) return LIBUSB_ERROR_IO;
        if (scenario == SUBMIT_ERROR) return 0;
        complete(0, scenario == UNPLUG ? LIBUSB_TRANSFER_NO_DEVICE : LIBUSB_TRANSFER_COMPLETED);
        if (scenario == LATE_COMPLETION) rtlsdr_cancel_async(device);
        return 0;
    }
    if (events < 50) return 0; // Kernel callbacks arrive after cancellation returns.
    for (int i = 0; i < allocated; ++i) if (pending[i]) {
        complete(i, scenario == LATE_COMPLETION && i == 1 ? LIBUSB_TRANSFER_COMPLETED : LIBUSB_TRANSFER_CANCELLED);
        break;
    }
    return 0;
}
static void receive(unsigned char *buf, uint32_t length, void *ctx) {
    (void)buf; (void)length; (void)ctx;
    ++delivered;
    if (scenario == STOP) {
        assert(rtlsdr_cancel_async(device) == 0);
        rtlsdr_cancel_async(device); // Repeated Stop is harmless.
    }
}
int main(void) {
    for (int repeat = 0; repeat < 100; ++repeat) {
        for (scenario = STOP; scenario <= LATE_COMPLETION; ++scenario) {
            rtlsdr_dev_t dev = {0};
            device = &dev;
            memset(pending, 0, sizeof(pending));
            memset(cancelling, 0, sizeof(cancelling));
            memset(submitted, 0, sizeof(submitted));
            allocated = events = callbacks = delivered = freed = resubmits_after_stop = 0;
            int result = rtlsdr_read_async(&dev, receive, NULL, 16, 512);
            assert(freed == 16 && callbacks >= (scenario == SUBMIT_ERROR ? 4 : 16));
            assert(dev.async_status == RTLSDR_INACTIVE);
            assert(scenario == STOP || scenario == LATE_COMPLETION ? result == 0 : result < 0);
            assert(resubmits_after_stop == 0);
            if (scenario == STOP || scenario == LATE_COMPLETION) assert(delivered == 1);
        }
    }
    puts("PASS: 600 native RTL shutdowns; delayed cancellation, unplug, event errors, initial/resubmit failures, late completion, repeated Stop; no free before callback or resubmit after Stop.");
}

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "vdlm2.h"

extern int nbch;

unsigned int SDRINRATE = 2000000;
unsigned int SDRCLK = 500;
unsigned int Fc;
complex float Cbuff[RTLINBUFSZ / 2];

// vdlm2dec calls this input adapter with -r CENTER_HZ followed by channels in MHz.
int initRtl(char **argv, int index, thread_param_t *channels)
{
    if (!argv[index]) return 1;
    char *end;
    unsigned long center = strtoul(argv[index++], &end, 10);
    if (*end || center < 118000000 || center > 138000000) {
        fputs("Supply the I/Q center frequency in Hz after -r.\n", stderr);
        return 1;
    }
    Fc = (unsigned int)center;
    nbch = 0;
    for (; argv[index] && nbch < MAXNBCHANNELS; index++) {
        double frequency = strtod(argv[index], &end) * 1000000;
        if (*end || !(frequency >= 118000000 && frequency <= 138000000) ||
            labs((long)frequency - (long)Fc) > SDRINRATE / 2 - 2 * STEPRATE) {
            fprintf(stderr, "Invalid VDL frequency: %s\n", argv[index]);
            return 1;
        }
        int hz = (int)(frequency + 0.5);
        channels[nbch].chn = nbch;
        channels[nbch].Fr = hz;
        channels[nbch].Fo = hz - (int)Fc;
        nbch++;
    }
    if (!nbch || argv[index]) {
        fputs("Supply one to eight VDL channel frequencies.\n", stderr);
        return 1;
    }
    fprintf(stderr, "Reading CU8 from stdin at %u Hz, %u samples/s.\n", Fc, SDRINRATE);
    return 0;
}

int runRtlSample(void)
{
    unsigned char samples[RTLINBUFSZ];
    size_t count;
    while ((count = fread(samples, 1, sizeof(samples), stdin)) != 0) {
        if (count < sizeof(samples)) memset(samples + count, 127, sizeof(samples) - count);
        pthread_barrier_wait(&Bar1);
        for (size_t i = 0; i < sizeof(samples) / 2; i++) {
            float real = samples[2 * i] - 127.5f;
            float imaginary = samples[2 * i + 1] - 127.5f;
            Cbuff[i] = real + imaginary * I;
        }
        pthread_barrier_wait(&Bar2);
    }
    // Let every channel finish its last block before the decoder drains its output queue.
    pthread_barrier_wait(&Bar1);
    return ferror(stdin) != 0;
}

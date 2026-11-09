#pragma once
#define USE_FAAD2 1
#define HAVE_FAAD2 1
#define HAVE_STRNDUP 1
#define HAVE_COMPLEX_I 1
#define LIBRARY_DEBUG_LEVEL 4
#ifndef CMPLXF
#define CMPLXF(x,y) ((float complex)((float)(x) + _Complex_I * (float)(y)))
#endif

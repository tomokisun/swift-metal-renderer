#include <stdint.h>

typedef struct {
    double height;
    double secondary;
    double microseconds;
} ReferenceStep;

ReferenceStep rapier_measure(int32_t index);

#include "CAtomicShim.h"
#include <stdlib.h>

void *artt_atomic64_create(int64_t value) {
    _Atomic(int64_t) *atom = malloc(sizeof(_Atomic(int64_t)));
    atomic_init(atom, value);
    return atom;
}

void artt_atomic64_destroy(void *atom) {
    free(atom);
}

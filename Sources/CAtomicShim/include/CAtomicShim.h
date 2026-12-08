// Atômicos de 64 bits para a versão do ARTT Cue para macOS 13 (o `Atomic` do módulo
// Synchronization só existe a partir do macOS 15). Sem trava: seguro no callback de áudio.
// O valor fica numa área própria (criada fora do áudio) e é acessado só por estas funções.
// `order` segue a numeração de memory_order do C11: 0 relaxed, 2 acquire, 3 release, 4 acq_rel, 5 seq_cst.
#ifndef CATOMICSHIM_H
#define CATOMICSHIM_H

#include <stdint.h>
#include <stdatomic.h>

void *artt_atomic64_create(int64_t value);
void artt_atomic64_destroy(void *atom);

static inline int64_t artt_atomic64_load(void *atom, int order) {
    return atomic_load_explicit((_Atomic(int64_t) *)atom, (memory_order)order);
}

static inline void artt_atomic64_store(void *atom, int64_t value, int order) {
    atomic_store_explicit((_Atomic(int64_t) *)atom, value, (memory_order)order);
}

static inline int64_t artt_atomic64_exchange(void *atom, int64_t value, int order) {
    return atomic_exchange_explicit((_Atomic(int64_t) *)atom, value, (memory_order)order);
}

static inline int64_t artt_atomic64_fetch_add(void *atom, int64_t delta, int order) {
    return atomic_fetch_add_explicit((_Atomic(int64_t) *)atom, delta, (memory_order)order);
}

#endif

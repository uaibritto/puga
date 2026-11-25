// Bloco 8, P0: fronteira C mínima com a biblioteca de medição em Rust.
#include <stddef.h>
#include <stdint.h>
uint8_t *p0_list_packed(const char *path, size_t *len, int32_t *err);
void p0_free(uint8_t *ptr, size_t len);

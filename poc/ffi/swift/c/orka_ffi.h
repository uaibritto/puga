// PoC-2, opção A — cabeçalho C escrito à mão.
// Espelha rust/c-abi/src/lib.rs. Qualquer divergência é um bug de memória:
// por isso, em produção, este arquivo seria gerado (cbindgen) e verificado no CI.

#ifndef ORKA_FFI_H
#define ORKA_FFI_H

#include <stddef.h>
#include <stdint.h>

typedef int32_t OrkaStatus;
enum {
    OrkaStatusOk = 0,
    OrkaStatusNullPointer = 1,
    OrkaStatusInvalidUtf8 = 2,
    OrkaStatusOffsetOutOfBounds = 3,
    OrkaStatusNotCharacterBoundary = 4,
    OrkaStatusInvalidRange = 5,
};

typedef struct OrkaDocument OrkaDocument;
typedef struct OrkaViewport OrkaViewport;

typedef struct {
    uint32_t start_byte;
    uint32_t length_bytes;
    uint8_t style;
} OrkaStyleSpan;

typedef struct {
    uint64_t revision;
    uint32_t first_line;
    const uint8_t *text;
    size_t text_length;
    const uint32_t *line_starts;
    size_t line_count;
    const OrkaStyleSpan *spans;
    size_t span_count;
} OrkaViewportView;

OrkaDocument *orka_document_create(const uint8_t *text, size_t text_length);
void orka_document_destroy(OrkaDocument *document);
uint64_t orka_document_revision(const OrkaDocument *document);
OrkaStatus orka_document_insert(OrkaDocument *document, size_t byte_offset, const uint8_t *text,
                                size_t text_length, uint64_t *out_revision);
OrkaStatus orka_document_delete(OrkaDocument *document, size_t start, size_t end, uint64_t *out_revision);

OrkaViewport *orka_document_viewport(const OrkaDocument *document, size_t first_line, size_t line_count);
OrkaViewportView orka_viewport_view(const OrkaViewport *viewport);
void orka_viewport_destroy(OrkaViewport *viewport);

typedef void (*OrkaEventCallback)(void *context, uint32_t sequence, uint64_t sent_nanoseconds);
typedef void (*OrkaReleaseCallback)(void *context);

// Os callbacks são chamados a partir de uma thread do Rust.
void orka_spawn_background_events(uint32_t event_count, OrkaEventCallback on_event,
                                  OrkaReleaseCallback release, void *context);

#endif

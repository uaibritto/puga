//! Conversões seguras entre índices UTF-16 e offsets de byte (bloco 3, E2).
//!
//! O app (método de entrada, acessibilidade) fala em UTF-16; o núcleo, em bytes
//! (ADR 0004). As conversões do `crop` a partir de um índice UTF-16 entram em pânico
//! no meio de um par de surrogates, e um pânico derruba o app (`panic = "abort"`).
//! Aqui nada entra em pânico: parte-se do início da linha (limite de byte sempre
//! válido) e percorre-se a linha, pulando pedaços inteiros. O custo é proporcional à
//! distância dentro da linha, não ao documento.

use crate::Document;

/// O que fazer com um índice UTF-16 que cai no meio de um par de surrogates.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Rounding {
    /// Arredonda para o início do caractere.
    Down,
    /// Arredonda para o fim do caractere.
    Up,
    /// Recusa com erro.
    Strict,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PositionError {
    /// Índice além do fim do texto.
    OutOfBounds { index: u64, len: u64 },
    /// Índice no meio de um par de surrogates (modo `Strict`).
    InsideSurrogatePair { index: u64 },
}

impl Document {
    /// Offset de byte do índice UTF-16 `index`.
    pub fn byte_of_utf16(&self, index: u64, rounding: Rounding) -> Result<u64, PositionError> {
        let len = self.utf16_len();
        if index > len {
            return Err(PositionError::OutOfBounds { index, len });
        }
        let line = self.line_of_utf16(index);
        let mut units = self.line_utf16_start(line).expect("linha válida");
        let line_start_byte = if (line as usize) < self.rope.line_len() { self.rope.byte_of_line(line as usize) } else { self.rope.byte_len() };
        let mut byte = line_start_byte;
        if units == index {
            return Ok(byte as u64);
        }
        // Percorre a partir do início da linha (inclui o terminador, se houver).
        for chunk in self.rope.byte_slice(line_start_byte..).chunks() {
            let chunk_units = chunk.encode_utf16().count() as u64;
            if units + chunk_units < index {
                units += chunk_units;
                byte += chunk.len();
                continue;
            }
            for c in chunk.chars() {
                let w = c.len_utf16() as u64;
                if units + w <= index {
                    units += w;
                    byte += c.len_utf8();
                    if units == index {
                        return Ok(byte as u64);
                    }
                    continue;
                }
                // `index` cai dentro de `c` (par de surrogates).
                return match rounding {
                    Rounding::Down => Ok(byte as u64),
                    Rounding::Up => Ok((byte + c.len_utf8()) as u64),
                    Rounding::Strict => Err(PositionError::InsideSurrogatePair { index }),
                };
            }
        }
        Ok(byte as u64)
    }

    /// Índice UTF-16 do offset de byte `byte`. Um offset no meio de um caractere
    /// UTF-8 é arredondado para o início dele; além do fim, para o fim do texto.
    pub fn utf16_of_byte(&self, byte: u64) -> u64 {
        let mut b = (byte as usize).min(self.rope.byte_len());
        while b > 0 && !self.rope.is_char_boundary(b) {
            b -= 1;
        }
        self.rope.utf16_code_unit_of_byte(b) as u64
    }
}

//! Análise do conteúdo carregado: codificação e fins de linha. Nada aqui altera bytes.

/// BOM de UTF-8.
pub const UTF8_BOM: &[u8] = b"\xEF\xBB\xBF";

/// Codificação do arquivo. Só UTF-8 é aceito (limitação do bloco 1).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Encoding {
    Utf8,
    Utf8WithBom,
}

/// Fins de linha encontrados no arquivo.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LineEndings {
    /// Nenhuma quebra de linha.
    None,
    Lf,
    Crlf,
    /// Mais de um tipo, ou `CR` isolado.
    Mixed,
}

/// Codificações reconhecidas pelo BOM que o Puga recusa (sem conversão silenciosa).
pub fn unsupported_bom(bytes: &[u8]) -> Option<&'static str> {
    if bytes.starts_with(b"\x00\x00\xFE\xFF") {
        Some("UTF-32 BE")
    } else if bytes.starts_with(b"\xFF\xFE\x00\x00") {
        Some("UTF-32 LE")
    } else if bytes.starts_with(b"\xFE\xFF") {
        Some("UTF-16 BE")
    } else if bytes.starts_with(b"\xFF\xFE") {
        Some("UTF-16 LE")
    } else {
        None
    }
}

/// Estatísticas de linhas de um texto, calculadas sem copiar o conteúdo.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct LineStats {
    pub lf: u64,
    pub crlf: u64,
    pub lone_cr: u64,
    /// Linhas, contando a última mesmo sem quebra final. Arquivo vazio: 0.
    pub lines: u64,
}

impl LineStats {
    pub fn endings(&self) -> LineEndings {
        let kinds = (self.lf > 0) as u8 + (self.crlf > 0) as u8 + (self.lone_cr > 0) as u8;
        match kinds {
            0 => LineEndings::None,
            1 if self.lf > 0 => LineEndings::Lf,
            1 if self.crlf > 0 => LineEndings::Crlf,
            _ => LineEndings::Mixed,
        }
    }
}

/// Conta fins de linha percorrendo os pedaços em ordem (um `\r\n` pode cruzar pedaços).
pub fn line_stats<'a>(chunks: impl Iterator<Item = &'a str>) -> LineStats {
    let mut s = LineStats::default();
    let mut pending_cr = false;
    let mut last: Option<u8> = None;
    for chunk in chunks {
        for &b in chunk.as_bytes() {
            if pending_cr {
                pending_cr = false;
                if b == b'\n' {
                    s.crlf += 1;
                    last = Some(b);
                    continue;
                }
                s.lone_cr += 1;
            }
            match b {
                b'\r' => pending_cr = true,
                b'\n' => s.lf += 1,
                _ => {}
            }
            last = Some(b);
        }
    }
    if pending_cr {
        s.lone_cr += 1;
        last = Some(b'\r');
    }
    let breaks = s.lf + s.crlf + s.lone_cr;
    s.lines = match last {
        None => 0,
        Some(b'\n' | b'\r') => breaks,
        Some(_) => breaks + 1,
    };
    s
}

#[cfg(test)]
mod tests {
    use super::*;

    fn stats(parts: &[&str]) -> LineStats {
        line_stats(parts.iter().copied())
    }

    #[test]
    fn conta_linhas_e_fins() {
        assert_eq!(stats(&[""]).lines, 0);
        assert_eq!(stats(&["a"]).lines, 1);
        assert_eq!(stats(&["a\n"]).lines, 1);
        assert_eq!(stats(&["a\nb"]).lines, 2);
        assert_eq!(stats(&["a\r\nb\r\n"]).endings(), LineEndings::Crlf);
        assert_eq!(stats(&["a\nb\r\n"]).endings(), LineEndings::Mixed);
        assert_eq!(stats(&["a\rb"]).endings(), LineEndings::Mixed);
        assert_eq!(stats(&["abc"]).endings(), LineEndings::None);
    }

    #[test]
    fn crlf_que_cruza_pedacos() {
        let s = stats(&["a\r", "\nb"]);
        assert_eq!((s.crlf, s.lf, s.lone_cr, s.lines), (1, 0, 0, 2));
        assert_eq!(stats(&["a\r"]).endings(), LineEndings::Mixed);
    }

    #[test]
    fn bom_nao_suportado() {
        assert_eq!(unsupported_bom(b"\xFF\xFEa\x00"), Some("UTF-16 LE"));
        assert_eq!(unsupported_bom(b"\xEF\xBB\xBFa"), None);
    }
}

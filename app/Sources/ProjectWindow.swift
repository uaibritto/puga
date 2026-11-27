// Bloco 8, P5: um projeto aberto (ADR 0006, D1, D7, T5).
//
// - Uma raiz por projeto; a árvore (`ProjectTree`) é uma só, e cada janela-aba do projeto
//   tem a própria barra lateral ligada a ela (D1).
// - As abas do projeto se agrupam por um identificador próprio, que não se mistura com o
//   de documentos soltos nem com o de outros projetos (critério 8).
// - Fechar a última aba (ou "Fechar projeto") encerra o projeto (T5).

import AppKit

@MainActor
final class ProjectController {
    /// Caminho canônico com que o projeto foi aberto, em bytes (reconhece o mesmo projeto
    /// ao abrir de novo; a identidade da raiz é do núcleo).
    let rootPath: Data
    let tree: ProjectTree
    let tabbingIdentifier = "dev.orka.project.\(UUID().uuidString)"

    init(rootPath: Data, tree: ProjectTree) {
        self.rootPath = rootPath
        self.tree = tree
    }
}

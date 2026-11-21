# PoC-1 — Amostragem de pilha do TextKit 2 durante a digitação

Gerado com `sample <pid> 4` (macOS) durante o cenário de digitação do TextKit 2, documento de 1 MiB, cursor no início do documento (`ORKA_CARET_FRACTION=0.001`), destaque desligado (`ORKA_TK2_HIGHLIGHT=0`). Trecho da thread principal, nomes de símbolos do sistema como o `sample` os reporta. Relatório: [poc-1-rendering.md](poc-1-rendering.md).

```text
    + !           : |   2749 -[NSTextView keyDown:]  (in AppKit) + 528  
    + !           : |   + 2749 -[NSView interpretKeyEvents:]  (in AppKit) + 156  
    + !           : |   +   2749 -[NSTextInputContext _handleEvent:allowingSyntheticEvent:]  (in AppKit) + 132  
    + !           : |   +     2749 -[NSTextInputContext _handleEvent:options:allowingSyntheticEvent:completionHandler:]  (in AppKit) + 1460  
    + !           : |   +       2749 __84-[NSTextInputContext _handleEvent:options:allowingSyntheticEvent:completionHandler:]_block_invoke.716  (in AppKit) + 304  
    + !           : |   +         2749 __84-[NSTextInputContext _handleEvent:options:allowingSyntheticEvent:completionHandler:]_block_invoke_5  (in AppKit) + 380  
    + !           : |   +           2749 -[NSKeyBindingManager(NSKeyBindingManager_MultiClients) flushTextForClient:]  (in AppKit) + 188  
    + !           : |   +             2749 -[NSTextInputContext(NSInputContext_WithCompletion) insertText:replacementRange:completionHandler:]  (in AppKit) + 224  
    + !           : |   +               2748 +[NSInputAnalytics(TrackedActionsManager) allowActionTrackingAnalyticsWithName:forAction:]  (in AppKit) + 160  
    + !           : |   +               ! 2748 -[NSTextView insertText:replacementRange:]  (in AppKit) + 136  
    + !           : |   +               !   2747 -[NSTextContentManager performEditingTransactionUsingBlock:]  (in UIFoundation) + 44  
    + !           : |   +               !   : 1915 -[NSTextView _insertText:replacementRange:]  (in AppKit) + 2288  
    + !           : |   +               !   : | 1423 -[NSTextStorage endEditing]  (in UIFoundation) + 84  
    + !           : |   +               !   : | + 1423 -[NSTextStorage _notifyEdited:range:changeInLength:invalidatedRange:]  (in UIFoundation) + 176  
    + !           : |   +               !   : | +   1373 -[NSTextContentStorage processEditingForTextStorage:edited:range:changeInLength:invalidatedRange:]  (in UIFoundation) + 1800  
    + !           : |   +               !   : | +   ! 1373 __NSTextContentStorageEnumerateCachedElementsInElementIndexRange  (in UIFoundation) + 164  
    + !           : |   +               !   : | +   !   1300 __98-[NSTextContentStorage processEditingForTextStorage:edited:range:changeInLength:invalidatedRange:]_block_invoke  (in UIFoundation) + 92
    + !           : |   +               !   : | +   !   : 374 -[NSTextContentStorage updateRangesForTextElement:locationDelta:]  (in UIFoundation) + 160  
    + !           : |   +               !   : | +   !   : | 139 -[NSCountableTextRange initWithRange:]  (in UIFoundation) + 196  
```

Leitura: das 2.749 amostras dentro de `-[NSTextView insertText:replacementRange:]`, 1.373 estão em `-[NSTextContentStorage processEditingForTextStorage:…]` enumerando os elementos (parágrafos) em cache e atualizando o intervalo de cada um (`updateRangesForTextElement:locationDelta:`).

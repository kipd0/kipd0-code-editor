# Build 01 editor decision

The Foundation editor is a UIKit UITextView wrapped by SourceEditor. SwiftUI owns navigation, a workspace owns the UTF-8 document and disk baseline, and ProjectDisk owns persistence. This keeps the text surface replaceable without changing project storage. Build 01 exercises the UIKit path through the application in the iPad persistence test.

| Candidate | Offline integration | Decision factors |
| --- | --- | --- |
| UITextView / TextKit | Bundled with iOS, no package or separate runtime | Native selection, marked text and system undo. Adequate for a plain-text foundation. Adding language-aware features ourselves would increase maintenance. |
| Runestone | Native Swift package with Tree-sitter language dependencies | Native code editing and incremental highlighting. Check grammar licenses, pinned versions, binary size, VoiceOver, input methods and deployment target before adoption. |
| CodeMirror 6 | Bundle the editor and selected language modules into local assets in WKWebView | Extension ecosystem, language support and transaction-based updates. Requires a versioned incremental message bridge and iPad keyboard, IME, undo and accessibility validation across WebKit. |

UIKit is provisional. No third-party engine ships in this build. Before choosing a permanent engine, exercise identical 1 MiB, Unicode composition, selection/undo and external keyboard cases on an iPad with each shortlisted surface. Record typing latency, memory, accessibility behavior and app size. The simulator persistence test alone cannot settle that choice.

[CodeMirror documentation](https://codemirror.net/docs/) · [Runestone](https://github.com/simonbs/Runestone) · [UITextView](https://developer.apple.com/documentation/uikit/uitextview)

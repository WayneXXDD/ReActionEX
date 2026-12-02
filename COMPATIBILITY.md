# ReActionEx compatibility build

Version 1.0.1.3 corrects the native hook declaration reported by Dalamud API 15. Original source: https://github.com/Taurenkey/ReActionEX

The original plugin identity, configuration source and command handlers are retained. The changes are dated in the affected source files. Original authors and license notices remain in place. Complete corresponding source, including the pinned dependency used by the build, is published as source.zip next to the package.

GitHub Actions verifies the compiled hook signatures against the SDK's generated native delegates, preserves the configuration source, and publishes the stable package only after checks pass. Automated checks are not an in-game test.


A build compatibility alias explicitly selects Lumina.Excel.ExcelPage in the pinned ECommons QuestDialogueText row. This preserves its original row type when the SDK also defines a native ExcelPage structure.

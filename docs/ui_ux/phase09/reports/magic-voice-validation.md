# Magic Todo, Focus and voice validation

The focused Flutter run passed 44 tests and one screenshot fixture on Windows using temporary Hive stores and synthetic tasks. The reference renderer used production widgets at 390 × 844 logical pixels with a 2× pixel ratio, light appearance, Forest Glow, and the local Arial fallback.

| Coverage | Passed | Observed behavior |
| --- | ---: | --- |
| [Magic Todo](../../../../test/magic_todo_test.dart) | 22 | Rule-based Breakdown, editable Estimate, Rewrite, Tone Check, Explain, and Decide. Includes three-tone comparison, copy export, validation, request cancellation, retry, and explicit application. Also covers keyboard navigation, a narrow large-text layout, and missing-runtime feedback. |
| [Magic Todo acceptance](../../../../test/magic_todo_acceptance_test.dart) | 8 | Focus start, background pause, checkpoint recovery, skip, and completion. Dictation recovers from silence and returns a transcript after retry. Failed and stale saves retain the preview. |
| [Voice task commands](../../../../test/voice_tasks_widget_test.dart) | 5 | A recording adapter exercises capture, microphone denial, and cancellation. A 320-pixel-wide typed-only state opens with a Task command field and shows the review before saving. Failed persistence keeps edits available for retry. |
| [Task form](../../../../test/task_form_test.dart) | 9 | An unsupported device offers a typed command that populates the form for review. The supported-device labels and add and edit flows also pass. |

The fixture captured six baseline images and five candidate images across Rewrite, Breakdown, Focus, typed commands, and the voice assistant with a simulated recording adapter. The extra baseline image is a scroll continuation of Rewrite. Both renders recorded zero layout errors. The baseline wrote its images and manifest before a teardown assertion from the platform override. The candidate fixture resets the override in the test body and passed.

The matched [Focus baseline](../before/widget-focus.png) and [Focus candidate](../after/widget-focus.png) show the same five-minute step in a two-step session with the same fixed Forest Glow wallpaper and crop. The candidate adds the timer state beside the planned time.

The widget tests simulate platform availability, microphone permission outcomes, and local generation. Hardware permissions, native audio transcription, and model import or inference with an actual GGUF file fall outside this focused run.

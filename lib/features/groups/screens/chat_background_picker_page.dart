import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../app/app_back_button.dart';
import '../../../core/l10n/app_strings.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/pubget_atmosphere.dart';
import '../../../core/widgets/pubget_snackbars.dart';
import '../providers/chat_provider.dart';
import '../widgets/chat_contrast_theme.dart';

/// Picks the per-group chat wallpaper.
///
/// Tapping a swatch persists it through [ChatProvider.updateBackground]; a
/// refused write surfaces an honest snackbar instead of failing silently, and
/// a pending write disables the grid so a double-tap cannot race itself.
class ChatBackgroundPickerPage extends StatefulWidget {
  const ChatBackgroundPickerPage({required this.current, super.key});

  final String? current;

  @override
  State<ChatBackgroundPickerPage> createState() =>
      _ChatBackgroundPickerPageState();
}

class _ChatBackgroundPickerPageState extends State<ChatBackgroundPickerPage> {
  bool _saving = false;

  Future<void> _select(String? backgroundId) async {
    if (_saving) return;
    setState(() => _saving = true);
    final result = await context
        .read<ChatProvider>()
        .updateBackground(backgroundId);
    if (!mounted) return;
    setState(() => _saving = false);
    if (result.isSuccess) {
      Navigator.pop(context);
      return;
    }
    PubgetSnackbars.showError(
      context,
      AppStrings.of(context).chatBackgroundUpdateFailed,
    );
  }

  @override
  Widget build(BuildContext context) {
    final copy = AppStrings.of(context);
    final current = widget.current;
    return Scaffold(
      appBar: AppBar(
        leading: AppBackButton.maybeOf(context),
        title: Text(copy.chatBackground),
      ),
      body: PubgetAtmosphere(
        child: IgnorePointer(
          ignoring: _saving,
          child: GridView.builder(
            padding: const EdgeInsets.all(AppSpacing.lg),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              crossAxisSpacing: AppSpacing.md,
              mainAxisSpacing: AppSpacing.md,
              childAspectRatio: 0.82,
            ),
            itemCount: pubgetChatBackgrounds.length,
            itemBuilder: (context, index) {
              final option = pubgetChatBackgrounds[index];
              final selected = option.$1 == current ||
                  (option.$1 == null &&
                      (current == null ||
                          current.isEmpty ||
                          current == kPubgetDefaultChatBackgroundId));
              final theme = ChatContrastTheme.fromBackground(option.$1);
              return Semantics(
                selected: selected,
                button: true,
                label: option.$2,
                child: InkWell(
                  borderRadius: BorderRadius.circular(AppRadius.lg),
                  onTap: () => _select(option.$1),
                  child: Ink(
                    decoration: theme.background.copyWith(
                      borderRadius: BorderRadius.circular(AppRadius.lg),
                      border: Border.all(
                        color: selected
                            ? Theme.of(context).colorScheme.secondary
                            : Colors.white54,
                        width: selected ? 4 : 1,
                      ),
                    ),
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        ColoredBox(color: theme.scrim),
                        Align(
                          alignment: Alignment.bottomCenter,
                          child: Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(AppSpacing.sm),
                            decoration: const BoxDecoration(
                              color: Colors.black54,
                              borderRadius: BorderRadius.vertical(
                                bottom: Radius.circular(AppRadius.lg),
                              ),
                            ),
                            child: Text(
                              option.$2,
                              textAlign: TextAlign.center,
                              style: const TextStyle(color: Colors.white),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

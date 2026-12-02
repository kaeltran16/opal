import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../controllers/providers.dart';
import '../../models/models.dart';
import '../../router.dart';
import '../../theme/theme.dart';
import '../../util/dates.dart';
import '../../util/format.dart';
import '../../widgets/press_scale.dart';
import 'sub_screen.dart';

/// The iCloud link to the ready-made Back Tap shortcut. It can only be made on
/// an iPhone, so it stays empty, and the link hidden, until initiative chunk 6.
const String backTapShortcutUrl = '';

const double _minTap = 44;
const double _rowMinHeight = 56;
const double _hairline = 1;
const double _stepNumberWidth = 24;
const List<FontFeature> _tabular = [FontFeature.tabularFigures()];

const _bankNameLabel = 'Name on your bank account';

const _automationSteps = [
  'In Shortcuts, open Automation, tap New Automation and choose Notification.',
  'Pick your bank app. Each bank app needs its own automation.',
  'Add a keyword every transaction alert contains, such as your currency.',
  'Choose Run Immediately.',
  "Add Opal's Capture bank notification action and pass it the "
      "notification's Body and Date.",
  'Leave Show result off, so Opal stays in the background.',
];

const _backTapSteps = [
  'In Shortcuts, make a shortcut that gets the on-screen text and passes it '
      'to Capture bank notification, with Show result on.',
  'In Settings, open Accessibility, Touch, Back Tap, and pick that shortcut '
      'for Double Tap.',
  'When an alert never came, open the payment in your bank app and double-tap '
      'the back of the phone.',
  "If your bank app blocks screen reading, send the text to Capture bank "
      'notification from the share sheet, or copy it and run the action on '
      'the clipboard.',
];

/// When a capture happened, as the screen and the You row show it: "Today,
/// 9:14 AM", "Yesterday, 6:05 PM", else "Sep 25, 9:14 AM".
String bankCaptureTimeLabel(DateTime at, DateTime now) {
  final day = relativeDateLabel(at, now);
  final date = day == 'Today' || day == 'Yesterday'
      ? day
      : '${kMonthsShort[at.month - 1]} ${at.day}';
  return '$date, ${clockTime(at)}';
}

/// You → Bank capture: what Pal skipped, with Add anyway, then the last
/// capture, the name to mask and how to set capture up. Showing the list marks
/// every skip seen.
class BankCaptureScreen extends ConsumerStatefulWidget {
  const BankCaptureScreen({super.key});

  @override
  ConsumerState<BankCaptureScreen> createState() => _BankCaptureScreenState();
}

class _BankCaptureScreenState extends ConsumerState<BankCaptureScreen> {
  @override
  void initState() {
    super.initState();
    // a skip that lands while the list is open is seen too.
    ref.listenManual(bankSkippedProvider, (_, next) {
      final skips = next.value;
      if (skips == null || skips.every((s) => s.seen)) return;
      ref.read(bankCaptureRepositoryProvider).markSkippedSeen().catchError(
          (Object e) => debugPrint('bank capture: marking skips seen failed: $e'));
    }, fireImmediately: true);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final quiet = AppType.subhead.copyWith(color: c.ink3);
    final skips = ref.watch(bankSkippedProvider).value ?? const <BankCapture>[];
    final last = ref.watch(bankLastCaptureProvider).value;
    final currency = ref.watch(appSettingsControllerProvider).currency;

    return SubScreen(
      eyebrow: 'Settings',
      title: 'Bank capture',
      children: [
        if (skips.isNotEmpty) ...[
          const SizedBox(height: Spacing.xxl),
          const _Heading('Skipped'),
          const SizedBox(height: Spacing.xs),
          Text("Pal didn't add these. Add any that were real.", style: quiet),
          const SizedBox(height: Spacing.md),
          for (final s in skips) _SkipRow(skip: s, currency: currency),
        ],
        const SizedBox(height: Spacing.xxl),
        _FactRow(
          title: 'Last capture',
          subtitle: last == null ? 'No captures yet' : bankCaptureTimeLabel(last, clock.now()),
        ),
        const SizedBox(height: Spacing.xxl),
        const _Heading(_bankNameLabel),
        const SizedBox(height: Spacing.xs),
        Text('Some banks write your name into transfer notes. Opal masks it '
            'before Pal reads an alert.', style: quiet),
        const SizedBox(height: Spacing.md),
        const _BankNameField(),
        const SizedBox(height: Spacing.xxl),
        const _Heading('Capture every alert'),
        const SizedBox(height: Spacing.xs),
        Text('A Shortcuts automation hands each bank alert to Opal. Automations '
            "can't be shared as links, so set one up by hand.", style: quiet),
        const SizedBox(height: Spacing.md),
        const _Steps(_automationSteps),
        const SizedBox(height: Spacing.xxl),
        const _Heading('Catch one it missed'),
        const SizedBox(height: Spacing.xs),
        Text('Back Tap captures what is on screen, for a payment the automation '
            'missed.', style: quiet),
        const SizedBox(height: Spacing.md),
        const _Steps(_backTapSteps),
        if (backTapShortcutUrl.isNotEmpty) const _ShortcutLink(),
      ],
    );
  }
}

/// The holder's name as their bank prints it, saved as typed.
class _BankNameField extends ConsumerStatefulWidget {
  const _BankNameField();

  @override
  ConsumerState<_BankNameField> createState() => _BankNameFieldState();
}

class _BankNameFieldState extends ConsumerState<_BankNameField> {
  late final _controller =
      TextEditingController(text: ref.read(settingsRepositoryProvider).bankAccountName);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      constraints: const BoxConstraints(minHeight: _rowMinHeight),
      padding: const EdgeInsets.symmetric(horizontal: Spacing.lg),
      alignment: Alignment.center,
      decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(Radii.inset)),
      child: Semantics(
        label: _bankNameLabel,
        child: TextField(
          controller: _controller,
          autocorrect: false,
          textCapitalization: TextCapitalization.characters,
          textInputAction: TextInputAction.done,
          cursorColor: c.ink,
          onChanged: (name) => ref
              .read(settingsRepositoryProvider)
              .setBankAccountName(name)
              .catchError((Object e) => debugPrint('bank capture: saving the name failed: $e')),
          style: AppType.body.copyWith(color: c.ink),
          decoration: InputDecoration(
            border: InputBorder.none,
            isCollapsed: true,
            hintText: 'As your bank writes it',
            hintStyle: AppType.body.copyWith(color: c.ink3),
          ),
        ),
      ),
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Semantics(
        header: true,
        child: Text(text, style: AppType.headline.copyWith(color: context.colors.ink)),
      );
}

/// A skipped capture: Pal's best-guess title and amount, its reason, then Add
/// anyway, which opens the entry sheet pre-filled with them.
class _SkipRow extends StatelessWidget {
  const _SkipRow({required this.skip, required this.currency});

  final BankCapture skip;
  final Currency currency;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final amount = skip.amount;
    final reason = skip.reason ?? 'no reason given';
    return Container(
      padding: const EdgeInsets.only(top: Spacing.md),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: c.hair, width: _hairline)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: Text(skip.title, style: AppType.callout.copyWith(color: c.ink))),
              const SizedBox(width: Spacing.md),
              Text(amount == null ? 'No amount' : formatCurrency(amount.abs(), currency),
                  style: AppType.subhead.copyWith(color: c.ink2, fontFeatures: _tabular)),
            ],
          ),
          const SizedBox(height: Spacing.xxs),
          Text('${reason[0].toUpperCase()}${reason.substring(1)}',
              style: AppType.subhead.copyWith(color: c.ink3)),
          Semantics(
            // its own node, so the row's text does not merge into its label.
            container: true,
            child: PressScale(
              onTap: () => context.pushNamed(AppRoute.newEntry.name, extra: skip),
              semanticLabel: 'Add anyway: ${skip.title}',
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: _minTap),
                child: Align(
                  widthFactor: 1,
                  alignment: AlignmentDirectional.centerStart,
                  child: Text('Add anyway', style: AppType.headline.copyWith(color: c.ink)),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A read-only hairline row: a title over its value.
class _FactRow extends StatelessWidget {
  const _FactRow({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      constraints: const BoxConstraints(minHeight: _rowMinHeight),
      padding: const EdgeInsets.symmetric(vertical: Spacing.sm),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: c.hair, width: _hairline)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(title, style: AppType.callout.copyWith(color: c.ink)),
          const SizedBox(height: Spacing.xxs),
          Text(subtitle, style: AppType.subhead.copyWith(color: c.ink3)),
        ],
      ),
    );
  }
}

/// Numbered setup steps.
class _Steps extends StatelessWidget {
  const _Steps(this.steps);

  final List<String> steps;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, step) in steps.indexed)
          Padding(
            padding: const EdgeInsets.only(bottom: Spacing.sm),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: MediaQuery.textScalerOf(context).scale(_stepNumberWidth),
                  child: Text('${i + 1}.',
                      style: AppType.subhead.copyWith(color: c.ink3, fontFeatures: _tabular)),
                ),
                Expanded(child: Text(step, style: AppType.subhead.copyWith(color: c.ink2))),
              ],
            ),
          ),
      ],
    );
  }
}

/// Copies the Back Tap shortcut's iCloud link, to open in Safari.
class _ShortcutLink extends StatelessWidget {
  const _ShortcutLink();

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      container: true,
      child: PressScale(
        onTap: () async {
          await Clipboard.setData(const ClipboardData(text: backTapShortcutUrl));
          if (!context.mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Link copied. Open it in Safari to add the shortcut.')),
          );
        },
        semanticLabel: 'Add the shortcut',
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: _minTap),
          child: Align(
            widthFactor: 1,
            alignment: AlignmentDirectional.centerStart,
            child: Text('Add the shortcut', style: AppType.headline.copyWith(color: c.ink)),
          ),
        ),
      ),
    );
  }
}

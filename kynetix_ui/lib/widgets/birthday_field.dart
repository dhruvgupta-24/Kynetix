import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import '../config/app_theme.dart';
import '../models/user_profile.dart';
import '../services/teen_mode.dart';

/// Kynetix is for 13 and up. From 13 to 17 it runs in teen mode, which
/// starts with a parent's OK (India's DPDP Act, s.9). The age always comes
/// from the birthday, never from a tick box.
const kMinimumAge = TeenMode.minimumAge;

/// Where a picked birthday stands.
enum BirthdayStatus { missing, ok, teen, tooYoung, implausible }

BirthdayStatus birthdayStatus(DateTime? dob, {DateTime? now}) {
  if (dob == null) return BirthdayStatus.missing;
  final age = UserProfile.ageOn(dob, now ?? DateTime.now());
  if (age < kMinimumAge) return BirthdayStatus.tooYoung;
  if (age < TeenMode.adultAge) return BirthdayStatus.teen;
  if (age > 100) return BirthdayStatus.implausible;
  return BirthdayStatus.ok;
}

/// A birthday Kynetix can go ahead with (adult, or teen mode).
bool birthdayAccepted(BirthdayStatus s) => s == BirthdayStatus.ok || s == BirthdayStatus.teen;

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

String formatBirthday(DateTime d) => '${d.day} ${_months[d.month - 1]} ${d.year}';

/// "When's your birthday?": one tap opens a year-first date picker. Says, in
/// the app's own voice, that the real date is all we want, then shows the
/// age it works out (or why it can't go on).
class BirthdayField extends StatelessWidget {
  const BirthdayField({super.key, required this.value, required this.onChanged, this.enabled = true});

  final DateTime? value;
  final ValueChanged<DateTime> onChanged;
  final bool enabled;

  Future<void> _pick(BuildContext context) async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: value ?? DateTime(now.year - 24, now.month, 1),
      firstDate: DateTime(now.year - 110),
      lastDate: now,
      initialDatePickerMode: DatePickerMode.year,
      helpText: 'YOUR BIRTHDAY',
      confirmText: 'That\'s the one',
      cancelText: 'Not now',
      // Day first, the way India writes dates (06/11/1999 is 6 November).
      // The app itself runs in plain English; only the picker switches.
      builder: (context, child) => Localizations.override(
        context: context,
        locale: const Locale('en', 'IN'),
        delegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        child: child!,
      ),
    );
    if (picked != null) {
      KHaptics.select();
      onChanged(DateTime(picked.year, picked.month, picked.day));
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = birthdayStatus(value);
    final age = value == null ? null : UserProfile.ageOn(value!, DateTime.now());
    final note = switch (status) {
      BirthdayStatus.missing =>
        'The real one. No fake ages here, this isn\'t that kind of app. We do the maths, and we might show up on the day.',
      BirthdayStatus.ok => 'That makes you $age. Noted, and the date is saved for later.',
      BirthdayStatus.teen =>
        'That makes you $age. Teen mode it is: same app, tuned for a body that is still growing. A parent just has to say yes.',
      BirthdayStatus.tooYoung =>
        'Kynetix is for $kMinimumAge and up. Come back on your ${kMinimumAge}th, we\'ll keep the lights on.',
      BirthdayStatus.implausible => 'That\'s a legendary birthday. Double check the year?',
    };
    final bad = status == BirthdayStatus.tooYoung || status == BirthdayStatus.implausible;
    final VoidCallback? open = enabled ? () => _pick(context) : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // excludeSemantics drops the InkWell's own tap action, so the
        // Semantics node carries it: TalkBack must be able to open the picker.
        Semantics(
          container: true,
          button: true,
          enabled: enabled,
          label: value == null ? 'Pick your birthday' : 'Birthday, ${formatBirthday(value!)}. Tap to change',
          onTap: open,
          excludeSemantics: true,
          child: InkWell(
            key: const ValueKey('birthday-field'),
            borderRadius: KRadius.md,
            onTap: open,
            child: Container(
              constraints: const BoxConstraints(minHeight: 56),
              padding: const EdgeInsets.symmetric(horizontal: KSpacing.lg, vertical: KSpacing.md),
              decoration: BoxDecoration(
                gradient: KShade.sunken(KColor.card),
                borderRadius: KRadius.md,
                border: Border.all(color: bad ? KColor.danger : KColor.hairline),
              ),
              child: Row(
                children: [
                  Icon(Icons.cake_outlined, size: 20, color: value == null ? KColor.textMuted : KColor.textSecondary),
                  const SizedBox(width: KSpacing.md),
                  Expanded(
                    child: Text(
                      value == null ? 'Pick your birthday' : formatBirthday(value!),
                      style: KText.bodyMedium.copyWith(
                        fontSize: 16,
                        color: value == null ? KColor.textMuted : KColor.textPrimary,
                        fontWeight: value == null ? FontWeight.w500 : FontWeight.w600,
                      ),
                    ),
                  ),
                  if (age != null && birthdayAccepted(status))
                    Text('$age', style: KText.numSmall.copyWith(fontSize: 16, color: KColor.textSecondary)),
                  const SizedBox(width: KSpacing.xs),
                  Icon(Icons.expand_more_rounded, size: 20, color: KColor.textMuted),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: KSpacing.sm),
        Semantics(
          liveRegion: true,
          child: Text(
            note,
            style: KText.caption.copyWith(
              color: bad ? KColor.danger : KColor.textSecondary,
              fontSize: 13,
              height: 1.45,
            ),
          ),
        ),
      ],
    );
  }
}

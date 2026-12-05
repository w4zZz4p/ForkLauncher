/*
 * ForkLauncher
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

import 'package:flauncher/flauncher_channel.dart';
import 'package:flutter/widgets.dart';

/// How long after a text field gets focus the keyboard is reconnected: long enough for the keyboard
/// to have opened and the dropped session to exist.
const tvKeyboardFixDelay = Duration(milliseconds: 600);

/// On the TCL TV (Android 12) the remote's arrows often can't move around the on-screen keyboard:
/// the app drops the keyboard's session when a text field opens (see restartTextInput in
/// MainActivity). Whenever a text field gets focus, this reconnects the keyboard shortly after.
void installTvKeyboardFix(FLauncherChannel channel) {
  FocusNode? lastTextField;
  FocusManager.instance.addListener(() {
    final focus = FocusManager.instance.primaryFocus;
    final isTextField = focus?.context?.findAncestorWidgetOfExactType<EditableText>() != null;
    if (!isTextField) {
      lastTextField = null;
      return;
    }
    if (identical(focus, lastTextField)) return;
    lastTextField = focus;
    Future.delayed(tvKeyboardFixDelay, () {
      if (identical(FocusManager.instance.primaryFocus, focus)) channel.restartTextInput();
    });
  });
}

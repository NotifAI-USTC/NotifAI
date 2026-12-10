import 'dart:io';

import 'package:flutter/foundation.dart';

// The OS string works with both the HarmonyOS fork and standard Flutter,
// which does not define TargetPlatform.ohos.
bool get isHarmonyOS => !kIsWeb && Platform.operatingSystem == 'ohos';

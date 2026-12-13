import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:alarm/alarm.dart';
import 'package:solo_app/home/checkin/local_storage.dart';
import 'package:solo_app/home/notification/history_store.dart';
import 'package:solo_app/home/notification/notification_api.dart';
import 'package:solo_app/home/checkin/checkin_api.dart';
import 'package:solo_app/home/checkin/notification_service.dart';
import 'package:solo_app/core/utils/app_size.dart';
import 'package:solo_app/core/utils/solo_sounds.dart';
import 'package:solo_app/widgets/solo_turquoise_animation.dart';
import 'package:solo_app/widgets/sos_radar_button.dart';

class CheckinScreen extends StatefulWidget {
  final String userName;
  final DateTime scheduledTime;
  final int alertWindowHours;
  final int? testWindowSeconds;

  const CheckinScreen({
    super.key,
    required this.userName,
    required this.scheduledTime,
    this.alertWindowHours = 2,
    this.testWindowSeconds,
  });

  Duration get _alertWindowDuration => testWindowSeconds != null
      ? Duration(seconds: testWindowSeconds!)
      : Duration(hours: alertWindowHours);

  @override
  State<CheckinScreen> createState() => _CheckinScreenState();
}

class _CheckinScreenState extends State<CheckinScreen> {
  late int remainingSeconds;
  late int totalSeconds;
  Timer? timer;

  String state = "normal";
  bool isSOSPending = false;
  int sosSeconds = 20;
  Timer? sosTimer;

  // Section 2 Demo 1-5 takeover & freeze states
  Timer? _takeoverAutoDismissTimer;
  late DateTime _displayScheduledTime;
  bool _isConfirmed = false;
  bool _wasYellowBeforeConfirm = false;
  bool _isFrozen = false;
  double _frozenProgress = 1.0;

  int _radarPulseCount = 0;
  Timer? _radarSoundTimer;
  AudioPlayer? _radarAudioPlayer;
  AudioPlayer? _cuePlayer;
  final Set<int> _playedPhases = {};

  @override
  void initState() {
    super.initState();
    _displayScheduledTime = widget.scheduledTime;
    NotificationService.isCheckinScreenActive = true;

    // Silence only the currently ringing alarm so background audio doesn't clash
    unawaited(() async {
      try {
        await Alarm.stop(1000);
        final alarms = await Alarm.getAlarms();
        for (final a in alarms) {
          if (await Alarm.isRinging(a.id)) {
            await Alarm.stop(a.id);
          }
        }
      } catch (e) {
        debugPrint("⚠️ Error stopping ringing alarm: $e");
      }
    }());

    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersive);
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
    ]);

    _calculateRemainingTime();
    _initPhasePlaybackOnStartup();
    startTimer();
    _startTakeoverAutoDismissTimer();
  }

  /// Every screen takeover (Phases 1-5) stays open for 20 seconds and
  /// auto-dismisses if the user does not tap Check-In or SOS.
  void _startTakeoverAutoDismissTimer() {
    _takeoverAutoDismissTimer?.cancel();
    if (state == "alert" || state == "confirmed" || isSOSPending) return;

    _takeoverAutoDismissTimer = Timer(const Duration(seconds: 20), () {
      if (!mounted || isSOSPending || state == "confirmed" || state == "alert") {
        return;
      }
      debugPrint("⏱️ [CheckinScreen] 20s takeover duration elapsed -> auto-dismissing");
      _dismissScreen();
    });
  }

  void _dismissScreen() {
    if (!mounted) return;
    _takeoverAutoDismissTimer?.cancel();
    timer?.cancel();
    sosTimer?.cancel();
    _stopRadarSoundLoop();
    NotificationService.isHandlingAlarm = false;
    NotificationService.isCheckinScreenActive = false;

    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    } else if (Platform.isAndroid) {
      SystemNavigator.pop();
    } else {
      exit(0);
    }
  }

  void _initPhasePlaybackOnStartup() {
    if (state == "waiting") return;

    final elapsedSeconds = totalSeconds - remainingSeconds;
    final t2 = (totalSeconds * 0.25).round();
    final t3 = (totalSeconds * 0.50).round();
    final t4 = (totalSeconds * 0.75).round();
    final warningWindow = widget.testWindowSeconds != null ? 10 : 120;
    final t5 = totalSeconds - warningWindow;

    if (remainingSeconds <= 0) {
      // Phase 6: Missed check-in alert triggered on launch
      _playedPhases.addAll([1, 2, 3, 4, 5]);
      state = "alert";
      remainingSeconds = 0;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) triggerAlert();
      });
      return;
    }

    if (elapsedSeconds >= t5) {
      _playedPhases.addAll([1, 2, 3, 4, 5]);
      _playCue(
        effectAsset: SoloSounds.screenTakeoverNotification,
        voiceAssetFor: (voice) => SoloSounds.phaseFinalWarning(voice),
      );
    } else if (elapsedSeconds >= t4) {
      _playedPhases.addAll([1, 2, 3, 4]);
      _playCue(
        effectAsset: SoloSounds.screenTakeoverNotification,
        voiceAssetFor: (voice) => SoloSounds.phaseReminder(voice, 4),
      );
    } else if (elapsedSeconds >= t3) {
      _playedPhases.addAll([1, 2, 3]);
      _playCue(
        effectAsset: SoloSounds.screenTakeoverNotification,
        voiceAssetFor: (voice) => SoloSounds.phaseReminder(voice, 3),
      );
    } else if (elapsedSeconds >= t2) {
      _playedPhases.addAll([1, 2]);
      _playCue(
        effectAsset: SoloSounds.screenTakeoverNotification,
        voiceAssetFor: (voice) => SoloSounds.phaseReminder(voice, 2),
      );
    } else {
      _playedPhases.add(1);
      _playCue(
        effectAsset: SoloSounds.screenTakeoverNotification,
        voiceAssetFor: (voice) => SoloSounds.phaseReminder(voice, 1),
      );
    }
  }

  Future<void> _playCue({
    String? effectAsset,
    required String Function(String voice) voiceAssetFor,
    bool waitForCompletion = false,
  }) async {
    try {
      _cuePlayer ??= AudioPlayer();
      await _cuePlayer?.stop();
      await _cuePlayer?.setReleaseMode(ReleaseMode.stop);

      if (effectAsset != null) {
        await _cuePlayer?.play(AssetSource(effectAsset.replaceFirst('assets/', '')));
        await Future.delayed(const Duration(milliseconds: 1400));
      }

      final voice = await LocalStorage.getVoice();
      if (voice != "None" && mounted) {
        await _cuePlayer?.stop();
        final completer = waitForCompletion ? Completer<void>() : null;
        StreamSubscription<void>? sub;
        if (completer != null) {
          sub = _cuePlayer?.onPlayerComplete.listen((_) {
            if (!completer.isCompleted) completer.complete();
          });
        }

        await _cuePlayer?.play(
          AssetSource(voiceAssetFor(voice).replaceFirst('assets/', '')),
        );

        if (completer != null) {
          await completer.future.timeout(
            const Duration(seconds: 7),
            onTimeout: () {},
          );
          await sub?.cancel();
        }
      }
    } catch (e) {
      debugPrint("⚠️ [CheckinScreen] Error playing SOLO voice cue: $e");
    }
  }

  void _calculateRemainingTime() {
    final now = DateTime.now();
    final deadline = widget.scheduledTime.add(widget._alertWindowDuration);

    totalSeconds = widget._alertWindowDuration.inSeconds;

    if (now.isBefore(widget.scheduledTime)) {
      remainingSeconds = widget.scheduledTime.difference(now).inSeconds;
      state = "waiting";
    } else {
      remainingSeconds = deadline.difference(now).inSeconds;
      _updateStateByTime();
    }
  }

  void startTimer() {
    timer?.cancel();
    if (state == "alert" || state == "confirmed" || _isFrozen) return;

    debugPrint("🟢 [CheckinScreen] startTimer() called | scheduledTime=${widget.scheduledTime} | alertWindow=${widget._alertWindowDuration}");
    timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted || _isFrozen || state == "confirmed") {
        t.cancel();
        return;
      }
      setState(() {
        final now = DateTime.now();
        final deadline = widget.scheduledTime.add(widget._alertWindowDuration);

        if (now.isBefore(widget.scheduledTime)) {
          state = "waiting";
          remainingSeconds = widget.scheduledTime.difference(now).inSeconds;
        } else {
          remainingSeconds = deadline.difference(now).inSeconds;
          _updateStateByTime();
          _checkPhaseTriggers();

          if (remainingSeconds <= 0) {
            state = "alert";
            remainingSeconds = 0;
            debugPrint("🚨 [CheckinScreen] Deadline passed with NO check-in -> calling triggerAlert()");
            t.cancel();
            triggerAlert();
          }
        }
      });
    });
  }

  void _checkPhaseTriggers() {
    if (state == "confirmed" || state == "alert" || isSOSPending) return;

    final elapsedSeconds = totalSeconds - remainingSeconds;
    final t2 = (totalSeconds * 0.25).round();
    final t3 = (totalSeconds * 0.50).round();
    final t4 = (totalSeconds * 0.75).round();
    final warningWindow = widget.testWindowSeconds != null ? 10 : 120;
    final t5 = totalSeconds - warningWindow;

    // Phase 2: 25% past scheduled time (+15m in 1hr, +30m in 2hr)
    if (elapsedSeconds >= t2 && !_playedPhases.contains(2)) {
      _playedPhases.add(2);
      Alarm.isRinging(1100).then((isAlarmRinging) {
        if (!isAlarmRinging && mounted) {
          unawaited(_playCue(
            effectAsset: SoloSounds.screenTakeoverNotification,
            voiceAssetFor: (voice) => SoloSounds.phaseReminder(voice, 2),
          ));
        }
      });
    }

    // Phase 3: 50% past scheduled time (+30m in 1hr, +60m in 2hr)
    if (elapsedSeconds >= t3 && !_playedPhases.contains(3)) {
      _playedPhases.add(3);
      Alarm.isRinging(1101).then((isAlarmRinging) {
        if (!isAlarmRinging && mounted) {
          unawaited(_playCue(
            effectAsset: SoloSounds.screenTakeoverNotification,
            voiceAssetFor: (voice) => SoloSounds.phaseReminder(voice, 3),
          ));
        }
      });
    }

    // Phase 4: 75% past scheduled time (+45m in 1hr, +90m in 2hr)
    if (elapsedSeconds >= t4 && !_playedPhases.contains(4)) {
      _playedPhases.add(4);
      Alarm.isRinging(1102).then((isAlarmRinging) {
        if (!isAlarmRinging && mounted) {
          unawaited(_playCue(
            effectAsset: SoloSounds.screenTakeoverNotification,
            voiceAssetFor: (voice) => SoloSounds.phaseReminder(voice, 4),
          ));
        }
      });
    }

    // Phase 5: Final Warning (2 Mins Before Alert: +58m in 1hr, +118m in 2hr)
    if (elapsedSeconds >= t5 && !_playedPhases.contains(5)) {
      _playedPhases.add(5);
      Alarm.isRinging(1103).then((isAlarmRinging) {
        if (!isAlarmRinging && mounted) {
          unawaited(_playCue(
            effectAsset: SoloSounds.screenTakeoverNotification,
            voiceAssetFor: (voice) => SoloSounds.phaseFinalWarning(voice),
          ));
        }
      });
    }
  }

  void _updateStateByTime() {
    if (state == "alert" && !isSOSPending) return;
    final warningWindow = widget.testWindowSeconds != null ? 10 : 120;
    if (remainingSeconds <= warningWindow) {
      state = "warning";
    } else {
      state = "normal";
    }
  }

  Future<DateTime> _resolveNextScheduledTime() async {
    final now = DateTime.now();
    final minutesList = await LocalStorage.getScheduleMinutes();
    if (minutesList.isEmpty) {
      return widget.scheduledTime.add(const Duration(days: 1));
    }

    final sorted = [...minutesList]..sort();
    for (final mins in sorted) {
      final candidate = DateTime(now.year, now.month, now.day, mins ~/ 60, mins % 60);
      if (candidate.isAfter(now.add(const Duration(minutes: 1)))) {
        return candidate;
      }
    }

    final tomorrow = now.add(const Duration(days: 1));
    final first = sorted.first;
    return DateTime(tomorrow.year, tomorrow.month, tomorrow.day, first ~/ 60, first % 60);
  }

  Future<void> onCheckin() async {
    debugPrint("👉 [CheckinScreen] onCheckin() tapped | current state=$state");
    if (state == "waiting" || _isFrozen || state == "confirmed" || state == "alert") {
      return;
    }

    _takeoverAutoDismissTimer?.cancel();
    timer?.cancel();
    sosTimer?.cancel();
    _stopRadarSoundLoop();

    final wasYellow = state == "warning";
    await NotificationService.cancelAllCheckinNotifications();

    final cueFuture = _playCue(
      effectAsset: SoloSounds.checkinButtonTapped,
      voiceAssetFor: (voice) => SoloSounds.checkinConfirmed(voice),
      waitForCompletion: true,
    );

    final nextTime = await _resolveNextScheduledTime();
    final apiOk = await CheckinApi.confirmCheckin();
    debugPrint("📡 [CheckinScreen] CheckinApi.confirmCheckin() -> success=$apiOk");
    await LocalStorage.savePreviousCheckinTime(DateTime.now());

    await HistoryStore.logCheckin(
      status: "CHECKED_IN",
      scheduledTime: widget.scheduledTime,
    );

    if (!mounted) return;

    setState(() {
      _wasYellowBeforeConfirm = wasYellow;
      state = "confirmed";
      _isConfirmed = true;
      _displayScheduledTime = nextTime;
      remainingSeconds = widget._alertWindowDuration.inSeconds;
      isSOSPending = false;
    });

    await cueFuture;
    await Future.delayed(const Duration(milliseconds: 600));

    _dismissScreen();
  }

  Future<void> triggerAlert() async {
    if (_isFrozen) return;
    _takeoverAutoDismissTimer?.cancel();
    timer?.cancel();
    sosTimer?.cancel();
    _stopRadarSoundLoop();

    if (mounted) {
      setState(() {
        _frozenProgress = getProgress();
        _isFrozen = true;
        state = "alert";
        isSOSPending = false;
      });
    }

    debugPrint("🚨 [CheckinScreen] triggerAlert() STARTED (missed check-in, no manual SOS)");
    final contacts = await LocalStorage.getContacts();
    final contactNames = contacts
        .map((e) => e["name"] ?? "")
        .where((e) => e.trim().isNotEmpty)
        .toList();

    await HistoryStore.logCheckin(
      status: "MISSED",
      scheduledTime: widget.scheduledTime,
    );
    await HistoryStore.logAlert(
      type: "MISSED",
      contacts: contactNames,
    );

    unawaited(NotificationService.showPausedNotification());

    if (!_playedPhases.contains(6)) {
      _playedPhases.add(6);
      await _playCue(
        effectAsset: SoloSounds.screenTakeoverNotification,
        voiceAssetFor: (voice) => SoloSounds.phaseAlertSent(voice),
        waitForCompletion: true,
      );
    }

    // Demo 2: Last screen dismisses in ~5 secs after VO ends
    await Future.delayed(const Duration(seconds: 5));
    _dismissScreen();
  }

  void _startRadarSoundLoop() {
    _stopRadarSoundLoop();
    _radarPulseCount = 1;
    _playRadarPing();
    _radarSoundTimer = Timer.periodic(const Duration(milliseconds: 2500), (t) {
      if (!mounted || !isSOSPending || _radarPulseCount >= 8) {
        t.cancel();
        return;
      }
      _radarPulseCount++;
      _playRadarPing();
    });
  }

  Future<void> _playRadarPing() async {
    try {
      _radarAudioPlayer ??= AudioPlayer();
      await _radarAudioPlayer?.play(
        AssetSource(SoloSounds.sosButtonTapped.replaceFirst('assets/', '')),
      );
    } catch (e) {
      debugPrint("⚠️ [CheckinScreen] Error playing radar ping: $e");
    }
  }

  void _stopRadarSoundLoop() {
    _radarSoundTimer?.cancel();
    _radarSoundTimer = null;
    _radarPulseCount = 0;
    try {
      _radarAudioPlayer?.stop();
      _radarAudioPlayer?.dispose();
    } catch (_) {}
    _radarAudioPlayer = null;
  }

  void onSOS() {
    debugPrint("🔴 [CheckinScreen] onSOS() tapped | isSOSPending(before)=$isSOSPending | sosSeconds=$sosSeconds");
    if (_isFrozen || state == "confirmed" || (state == "alert" && !isSOSPending)) {
      return;
    }

    _takeoverAutoDismissTimer?.cancel();

    if (!isSOSPending) {
      debugPrint("🕐 [CheckinScreen] SOS 1st tap -> starting 20s confirm countdown");
      setState(() {
        isSOSPending = true;
        sosSeconds = 20;
      });
      _startRadarSoundLoop();
      unawaited(_playCue(
        voiceAssetFor: (voice) => SoloSounds.sosTappedOnce(voice),
      ));

      sosTimer?.cancel();
      sosTimer = Timer.periodic(const Duration(seconds: 1), (t) {
        if (!mounted) {
          t.cancel();
          return;
        }
        if (sosSeconds > 0) {
          setState(() {
            sosSeconds--;
          });
        }

        if (sosSeconds <= 0) {
          t.cancel();
          _stopRadarSoundLoop();
          debugPrint("⌛ [CheckinScreen] Demo 4: SOS 20s expired without 2nd tap -> auto-dismissing (does not return to previous state)");
          Future.delayed(const Duration(milliseconds: 500), () {
            if (mounted && isSOSPending) {
              _dismissScreen();
            }
          });
        }
      });
    } else {
      debugPrint("🔴 [CheckinScreen] SOS 2nd tap within 20s -> cancelling timer, calling triggerSosAlert()");
      sosTimer?.cancel();
      _stopRadarSoundLoop();
      triggerSosAlert();
    }
  }

  Future<void> triggerSosAlert() async {
    if (_isFrozen) return;
    debugPrint("🚨 [CheckinScreen] triggerSosAlert() STARTED");
    _takeoverAutoDismissTimer?.cancel();
    timer?.cancel();
    sosTimer?.cancel();
    _stopRadarSoundLoop();

    if (mounted) {
      setState(() {
        _frozenProgress = getProgress();
        _isFrozen = true;
        state = "alert";
        isSOSPending = false;
        sosSeconds = 20;
      });
    }

    final contacts = await LocalStorage.getContacts();
    final contactNames = contacts
        .map((e) => e["name"] ?? "")
        .where((e) => e.trim().isNotEmpty)
        .toList();

    final apiOk = await NotificationApi.triggerSos();
    debugPrint("📡 [CheckinScreen] NotificationApi.triggerSos() -> backend call success=$apiOk");

    await HistoryStore.logAlert(
      type: "SOS",
      contacts: contactNames,
    );
    unawaited(NotificationService.showPausedNotification());

    // Demo 5: 2nd tap sound + "Alert sent" VO, then auto-dismiss ~5 secs after VO ends
    await _playCue(
      effectAsset: SoloSounds.sosButtonTapped,
      voiceAssetFor: (voice) => SoloSounds.phaseAlertSent(voice),
      waitForCompletion: true,
    );

    await Future.delayed(const Duration(seconds: 5));
    _dismissScreen();
  }

  String _getStatusText() {
    if (state == "confirmed") {
      return "Check-in confirmed\nGlad you're OK";
    }
    if (state == "alert" && !isSOSPending) {
      return "Alert sent to contacts";
    }
    if (isSOSPending) {
      return "Tap SOS again to confirm";
    }
    if (state == "waiting") {
      return "Check-in time: ${_formatTimeOnly(_displayScheduledTime)} ${_formatAmPm(_displayScheduledTime)}";
    }
    final displayName = LocalStorage.userNameNotifier.value.isNotEmpty
        ? LocalStorage.userNameNotifier.value
        : (widget.userName.isNotEmpty ? widget.userName : "User");
    return "Hi $displayName, tap to check in";
  }

  String _formatAmPm(DateTime time) => time.hour >= 12 ? "PM" : "AM";

  String _formatTimeOnly(DateTime time) {
    int hour = time.hour % 12;
    if (hour == 0) hour = 12;
    return "$hour:${time.minute.toString().padLeft(2, "0")}";
  }

  double getProgress() {
    if (_isFrozen) return _frozenProgress;
    if (state == "waiting" || state == "confirmed") return 1.0;
    return (remainingSeconds / totalSeconds).clamp(0.0, 1.0);
  }

  String _getFormattedDate(DateTime dt) {
    final now = DateTime.now();
    final isToday = dt.year == now.year && dt.month == now.month && dt.day == now.day;
    final isTomorrow = dt.year == now.add(const Duration(days: 1)).year &&
        dt.month == now.add(const Duration(days: 1)).month &&
        dt.day == now.add(const Duration(days: 1)).day;
    final months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
    final dayLabel = isToday ? "Today" : (isTomorrow ? "Tomorrow" : "${dt.day}");
    if (isToday || isTomorrow) {
      return "$dayLabel, ${dt.day} ${months[dt.month - 1]}";
    }
    return "${dt.day} ${months[dt.month - 1]}";
  }

  @override
  void dispose() {
    NotificationService.isHandlingAlarm = false;
    NotificationService.isCheckinScreenActive = false;
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    _takeoverAutoDismissTimer?.cancel();
    timer?.cancel();
    sosTimer?.cancel();
    _stopRadarSoundLoop();
    _cuePlayer?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool showYellow =
        (state == "warning" || (state == "confirmed" && _wasYellowBeforeConfirm)) && !isSOSPending;

    return Scaffold(
      backgroundColor: const Color(0xFF002C3E),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            return SingleChildScrollView(
              physics: const ClampingScrollPhysics(),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight),
                child: IntrinsicHeight(
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: 24.w, vertical: 12.h),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _getFormattedDate(_displayScheduledTime),
                          style: TextStyle(
                            color: const Color(0xFF68A8AF),
                            fontSize: 18.sp,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        SizedBox(height: 6.h),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(
                              _formatTimeOnly(_displayScheduledTime),
                              style: TextStyle(
                                color: const Color(0xFFB5D43C),
                                fontSize: 58.sp,
                                fontWeight: FontWeight.w500,
                                height: 0.95,
                              ),
                            ),
                            Padding(
                              padding: EdgeInsets.only(left: 4.w, bottom: 8.h),
                              child: Text(
                                _formatAmPm(_displayScheduledTime),
                                style: TextStyle(
                                  color: const Color(0xFFB5D43C),
                                  fontSize: 22.sp,
                                  fontWeight: FontWeight.w400,
                                ),
                              ),
                            ),
                          ],
                        ),
                        Text(
                          _isConfirmed ? "Next Scheduled Check-in" : "Scheduled Check-In",
                          style: TextStyle(
                            color: const Color(0xFF68A8AF),
                            fontSize: 20.sp,
                            fontWeight: FontWeight.w400,
                            height: 0.95,
                          ),
                        ),

                        const Spacer(flex: 2),

                        /// CIRCLE + BUTTON
                        Center(
                          child: Stack(
                            alignment: Alignment.center,
                            children: [
                              SizedBox(
                                height: 280.w,
                                width: 280.w,
                                child: CircularProgressIndicator(
                                  value: getProgress(),
                                  strokeWidth: 6.w,
                                  strokeCap: StrokeCap.round,
                                  backgroundColor: const Color(0xFF2D6F81),
                                  valueColor: const AlwaysStoppedAnimation(Color(0xFF78AEBE)),
                                ),
                              ),
                              SoloTurquoiseAnimation(
                                size: 236.w,
                                enablePulse: !_isFrozen,
                                isHappy: state == "confirmed",
                                isSad: state == "alert" && !isSOSPending,
                                isRed: isSOSPending || state == "alert",
                                isYellow: showYellow,
                                onTap: _isFrozen ? null : onCheckin,
                              ),
                            ],
                          ),
                        ),

                        SizedBox(height: 14.h),

                        /// TEXT
                        Center(
                          child: Text(
                            _getStatusText(),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: const Color(0xFFD1D9E0),
                              fontSize: 18.sp,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),

                        /// TIMER & SOS BUTTON
                        const Spacer(flex: 3),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    "Alert In",
                                    style: TextStyle(
                                      color: const Color(0xFF6DA0AF),
                                      fontSize: 16.sp,
                                      fontWeight: FontWeight.w400,
                                    ),
                                  ),
                                  SizedBox(height: 2.h),
                                  Row(
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    children: [
                                      Text(
                                        "${remainingSeconds ~/ 3600}",
                                        style: TextStyle(
                                          color: const Color(0xFF6DA0AF),
                                          fontSize: 24.sp,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                      Padding(
                                        padding: EdgeInsets.only(bottom: 6.h, left: 4.w),
                                        child: Text(
                                          "HR",
                                          style: TextStyle(
                                            color: const Color(0xFF6DA0AF),
                                            fontSize: 14.sp,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ),
                                      SizedBox(width: 8.w),
                                      Text(
                                        "${(remainingSeconds % 3600) ~/ 60}".padLeft(2, '0'),
                                        style: TextStyle(
                                          color: const Color(0xFF6DA0AF),
                                          fontSize: 24.sp,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                      Padding(
                                        padding: EdgeInsets.only(bottom: 6.h, left: 4.w),
                                        child: Text(
                                          "MIN",
                                          style: TextStyle(
                                            color: const Color(0xFF6DA0AF),
                                            fontSize: 14.sp,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ),
                                      SizedBox(width: 8.w),
                                      Text(
                                        "${remainingSeconds % 60}".padLeft(2, '0'),
                                        style: TextStyle(
                                          color: const Color(0xFF6DA0AF),
                                          fontSize: 24.sp,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                      Padding(
                                        padding: EdgeInsets.only(bottom: 6.h, left: 4.w),
                                        child: Text(
                                          "SEC",
                                          style: TextStyle(
                                            color: const Color(0xFF6DA0AF),
                                            fontSize: 14.sp,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            SosRadarButton(
                              active: isSOSPending,
                              seconds: sosSeconds,
                              confirmed: state == "alert" && !isSOSPending,
                              onTap: _isFrozen ? null : onSOS,
                              size: 104.w,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

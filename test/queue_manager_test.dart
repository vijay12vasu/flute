import 'dart:math';

import 'package:flutter_test/flutter_test.dart';

import 'package:flute/audio/playable_track.dart';
import 'package:flute/audio/queue_manager.dart';
import 'package:flute/cloud_providers/cloud_models.dart';

PlayableTrack _track(int id, {String? title, String? artist, String? album}) {
  return PlayableTrack(
    trackId: id,
    cloudType: CloudProviderType.googleDrive,
    remoteFileId: 'remote-$id',
    title: title ?? 'Track $id',
    artist: artist ?? 'Artist $id',
    album: album,
    durationMs: 180000,
  );
}

void main() {
  group('QueueManager', () {
    test(
      'playNow replaces queue, supports startIndex, and handles empty list',
      () {
        final QueueManager queue = QueueManager();
        final List<PlayableTrack> list = <PlayableTrack>[
          _track(1),
          _track(2),
          _track(3),
        ];

        final PlayableTrack? selected = queue.playNow(list, startIndex: 1);
        expect(selected, list[1]);
        expect(queue.currentIndex, 1);
        expect(queue.tracks, list);

        final PlayableTrack? emptyResult = queue.playNow(
          const <PlayableTrack>[],
        );
        expect(emptyResult, isNull);
        expect(queue.isEmpty, isTrue);
        expect(queue.currentIndex, -1);
      },
    );

    test(
      'playNext and addToQueue insert cleanly in empty and active queues',
      () {
        final QueueManager queue = QueueManager();
        final PlayableTrack t1 = _track(1);
        final PlayableTrack t2 = _track(2);
        final PlayableTrack t3 = _track(3);
        final PlayableTrack t4 = _track(4);

        queue.addToQueue(t1);
        expect(queue.currentTrack, t1);
        expect(queue.currentIndex, 0);

        queue.addToQueue(t2);
        queue.playNext(t3);
        queue.addToQueue(t4);

        expect(queue.tracks, <PlayableTrack>[t1, t3, t2, t4]);
        expect(queue.currentIndex, 0);
      },
    );

    test('removeAt and reorder keep currentTrack anchored', () {
      final QueueManager queue = QueueManager();
      final List<PlayableTrack> list = <PlayableTrack>[
        _track(1),
        _track(2),
        _track(3),
        _track(4),
      ];
      queue.playNow(list, startIndex: 2); // current = track 3

      queue.removeAt(0); // removes track 1 -> current moves from 2 to 1
      expect(queue.currentTrack, list[2]);
      expect(queue.currentIndex, 1);

      queue.reorder(1, 2); // moves track 3 to end
      expect(queue.tracks, <PlayableTrack>[list[1], list[3], list[2]]);
      expect(queue.currentTrack, list[2]);
      expect(queue.currentIndex, 2);
    });

    test(
      'repeat off, one, and all govern moveToNext, moveToPrevious, peekNext',
      () {
        final QueueManager queue = QueueManager();
        final List<PlayableTrack> list = <PlayableTrack>[_track(1), _track(2)];
        queue.playNow(list, startIndex: 1);

        // Repeat off at end of queue
        queue.setRepeatMode(FluteRepeatMode.off);
        expect(queue.peekNextTrack(isAutoAdvance: true), isNull);
        expect(queue.moveToNext(isAutoAdvance: true), isNull);
        expect(queue.currentIndex, 1);

        // Repeat one repeats current track on auto-advance, advances manually
        queue.setRepeatMode(FluteRepeatMode.one);
        expect(queue.peekNextTrack(isAutoAdvance: true), list[1]);
        expect(queue.moveToNext(isAutoAdvance: true), list[1]);
        expect(queue.moveToNext(isAutoAdvance: false), isNull);

        // Repeat all wraps forward and backward
        queue.setRepeatMode(FluteRepeatMode.all);
        expect(queue.peekNextTrack(isAutoAdvance: true), list[0]);
        expect(queue.moveToNext(isAutoAdvance: true), list[0]);
        expect(queue.currentIndex, 0);
        expect(queue.moveToPrevious(), list[1]);
        expect(queue.currentIndex, 1);
      },
    );

    test('Fisher-Yates shuffle pins current track at 0 and restores original order', () {
      final QueueManager queue = QueueManager(random: Random(42));
      final List<PlayableTrack> original = List<PlayableTrack>.generate(
        8,
        (int i) => _track(i + 1),
      );
      queue.playNow(original, startIndex: 3); // track 4

      queue.setShuffleEnabled(true);
      expect(queue.shuffleEnabled, isTrue);
      expect(queue.currentIndex, 0);
      expect(queue.currentTrack, original[3]);
      expect(queue.tracks.length, original.length);
      expect(queue.tracks.toSet(), original.toSet());
      expect(queue.tracks, isNot(equals(original)));

      // Move to another track while shuffled, then disable shuffle
      final PlayableTrack? nextShuffled = queue.moveToNext();
      expect(nextShuffled, isNotNull);

      queue.setShuffleEnabled(false);
      expect(queue.shuffleEnabled, isFalse);
      expect(queue.tracks, original);
      expect(queue.currentTrack, nextShuffled);
      expect(queue.currentIndex, original.indexOf(nextShuffled!));
    });

    test('shuffle handles single-track and empty queues cleanly', () {
      final QueueManager queue = QueueManager(random: Random(7));
      queue.toggleShuffle();
      expect(queue.shuffleEnabled, isTrue);
      expect(queue.isEmpty, isTrue);

      final PlayableTrack solo = _track(99);
      queue.playNow(<PlayableTrack>[solo]);
      expect(queue.tracks, <PlayableTrack>[solo]);
      expect(queue.currentIndex, 0);

      queue.toggleShuffle();
      expect(queue.shuffleEnabled, isFalse);
      expect(queue.tracks, <PlayableTrack>[solo]);
      expect(queue.currentIndex, 0);
    });

    test(
      'smart shuffle spaces artists and albums and restores source order',
      () {
        final QueueManager queue = QueueManager(random: Random(19));
        final List<PlayableTrack> original = <PlayableTrack>[
          _track(1, title: 'A1', artist: 'Artist A', album: 'Album A'),
          _track(2, title: 'A2', artist: 'Artist A', album: 'Album A'),
          _track(3, title: 'B1', artist: 'Artist B', album: 'Album B'),
          _track(4, title: 'C1', artist: 'Artist C', album: 'Album C'),
        ];
        queue.playNow(original, startIndex: 0);
        queue.setShuffleEnabled(true);
        for (int i = 1; i < queue.tracks.length; i++) {
          expect(queue.tracks[i - 1].artist, isNot(queue.tracks[i].artist));
          expect(queue.tracks[i - 1].album, isNot(queue.tracks[i].album));
        }
        queue.setShuffleEnabled(false);
        expect(queue.tracks, original);
      },
    );
  });
}

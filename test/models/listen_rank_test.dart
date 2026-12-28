// 概念版听歌排行（/youth/listen/rank → listenservice v3/get_list）解析：
// - lists[] 可能是顶层数组、分桶对象，歌曲字段可能在条目或 info 子对象；
// - 次数取 listen_count（服务端周期计数），不是云同步历史的 pc；
// - 保留 listen_total / data_date / total_week / total_history / cover。
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/music_models.dart';

void main() {
  group('ListenRanking.fromJson 概念版听歌排行解析', () {
    test('解析 data 内嵌形状：lists + listen_count + 总数/次数/起始日期/封面', () {
      final rank = ListenRanking.fromJson({
        'status': 1,
        'error_code': 0,
        'data': {
          'list_type': 0,
          'total_week': 9,
          'total_history': 500,
          'listen_total': 12345,
          'data_date': '2022年',
          'cover': 'https://a/1.jpg, https://a/2.jpg',
          'lists': [
            {
              'hash': 'h1',
              'mixsongid': 111,
              'name': 'Stay With Me',
              'singername': 'CHANYEOL、PUNCH',
              'listen_count': 67,
            },
            {
              'hash': 'h2',
              'mixsongid': 222,
              'name': '我们的爱',
              'singername': 'F.I.R.飞儿乐团',
              'listen_count': 66,
            },
          ],
        },
      }, type: 0);

      expect(rank.type, 0);
      expect(rank.totalWeek, 9);
      expect(rank.totalHistory, 500);
      expect(rank.listenTotal, 12345);
      expect(rank.dataDate, '2022年');
      expect(rank.dataDateLabel, '2022年');
      expect(rank.covers, ['https://a/1.jpg', 'https://a/2.jpg']);
      expect(rank.songs.length, 2);
      expect(rank.songs.first.song.title, 'Stay With Me');
      expect(rank.songs.first.song.artist, 'CHANYEOL / PUNCH');
      expect(rank.songs.first.song.hash, 'h1');
      expect(rank.songs.first.song.albumAudioId, '111');
      expect(rank.songs.first.playCount, 67);
      expect(rank.songs.last.playCount, 66);
    });

    test('歌曲信息嵌在 info 子对象、条目层带 mxid 与 listen_count 时同样解析', () {
      final rank = ListenRanking.fromJson({
        'status': 1,
        'lists': [
          {
            'mxid': 333,
            'listen_count': 58,
            'info': {
              'hash': 'h3',
              'name': '句号',
              'singername': 'G.E.M.邓紫棋',
              'album_sizable_cover': 'https://img/cover/{size}.jpg',
            },
          },
        ],
      });

      final first = rank.songs.single;
      expect(first.song.title, '句号');
      expect(first.song.artist, 'G.E.M.邓紫棋');
      // 条目层 mxid 回填为歌曲 id（播放/下载都靠它），info 层缺 id 不影响。
      expect(first.song.albumAudioId, '333');
      expect(first.song.hash, 'h3');
      expect(first.song.coverUrl, 'https://img/cover/480.jpg');
      // 次数在条目层、歌曲在 info 层——两处都查。
      expect(first.playCount, 58);
    });

    test('空 lists 是正常空榜（周榜空不掩盖 total_history / listen_total）', () {
      final rank = ListenRanking.fromJson({
        'status': 1,
        'total_week': 0,
        'total_history': 500,
        'listen_total': 12345,
        'lists': const [],
      }, type: 1);

      expect(rank.type, 1);
      expect(rank.songs, isEmpty);
      expect(rank.totalWeek, 0);
      expect(rank.totalHistory, 500);
      expect(rank.listenTotal, 12345);
      expect(rank.dataDate, isNull);
      expect(rank.covers, isEmpty);
    });

    test('lists 是分桶对象时展平所有数组', () {
      final rank = ListenRanking.fromJson({
        'lists': {
          'bucket1': [
            {
              'hash': 'a',
              'mixsongid': 1,
              'name': 'A',
              'singername': 'S',
              'listen_count': 3,
            },
          ],
          'bucket2': [
            {
              'hash': 'b',
              'mixsongid': 2,
              'name': 'B',
              'singername': 'S',
              'listen_count': 2,
            },
          ],
        },
      });

      expect(rank.songs.map((s) => s.song.title).toList(), ['A', 'B']);
      expect(rank.songs.map((s) => s.playCount).toList(), [3, 2]);
    });

    test('引擎把 data 提升到根、或直接返回列表时也能解析', () {
      final lifted = ListenRanking.fromJson({
        'status': 1,
        'lists': [
          {
            'hash': 'h',
            'mixsongid': 9,
            'name': 'N',
            'singername': 'S',
            'listen_count': 5,
          },
        ],
        'total_week': 5,
        'listen_total': 99,
      });
      expect(lifted.songs.single.playCount, 5);
      expect(lifted.totalWeek, 5);
      expect(lifted.listenTotal, 99);

      final bareList = ListenRanking.fromJson([
        {
          'FileHash': 'hf',
          'MixSongID': 10,
          'filename': '歌手 - 歌名',
          'singername': '歌手',
          'listen_count': '7',
        },
      ]);
      expect(bareList.songs.single.song.title, '歌名');
      expect(bareList.songs.single.song.hash, 'hf');
      expect(bareList.songs.single.playCount, 7);
    });

    test('缺次数/缺日期/脏数据不抛错：缺次数不显示，无效日期视为缺失', () {
      final rank = ListenRanking.fromJson({
        'data_date': '0',
        'listen_total': 'not-a-number',
        'lists': [
          {'hash': 'h1', 'name': '无次数', 'singername': 'S'},
          {'hash': '', 'mixsongid': 0, 'name': '', 'singername': ''},
          'not-a-map',
          {'listen_count': 3, 'info': {'hash': 'h2', 'name': '正常', 'singername': 'S'}},
        ],
      });

      expect(rank.songs.map((s) => s.song.title).toList(), ['无次数', '正常']);
      expect(rank.songs.first.playCount, 0);
      expect(rank.songs.last.playCount, 3);
      expect(rank.dataDate, isNull);
      expect(rank.listenTotal, 0);
    });

    test('实机形状（2026-12-28）：name=歌手 - 歌名、image 封面、duration 毫秒、周榜缺 listen_total', () {
      final week = ListenRanking.fromJson({
        'status': 1,
        'error_code': 0,
        'lists': const [],
        'total_week': 0,
        'total_history': 3059,
        'data_date': '20261226',
      }, type: 0);
      expect(week.songs, isEmpty);
      expect(week.listenTotal, 3059, reason: '周榜无 listen_total 时回退 total_history');
      expect(week.dataDateLabel, '2026-12-26');

      final all = ListenRanking.fromJson({
        'status': 1,
        'error_code': 0,
        'listen_total': 3059,
        'total_week': 0,
        'total_history': 3059,
        'data_date': '20261226',
        'lists': [
          {
            'hash': 'F44837F15D599BD6A4B6D3BF67136F7F',
            'album_audio_id': 52106134,
            'id': 24191478,
            'name': 'CHANYEOL、PUNCH - Stay With Me',
            'singername': 'CHANYEOL、PUNCH',
            'image': 'http://imge.kugou.com/stdmusic/400/cover.jpg',
            'duration': 192626,
            'listen_count': 67,
          },
        ],
      }, type: 1);

      final first = all.songs.single;
      expect(first.song.title, 'Stay With Me');
      expect(first.song.artist, 'CHANYEOL / PUNCH');
      // 歌曲 id 取 album_audio_id（条目层 id 是歌手 id，不能当歌曲 id）。
      expect(first.song.id, '52106134');
      expect(first.song.albumAudioId, '52106134');
      expect(first.song.coverUrl, 'http://imge.kugou.com/stdmusic/400/cover.jpg');
      expect(first.song.duration, const Duration(milliseconds: 192626));
      expect(first.playCount, 67);
      expect(all.listenTotal, 3059);
      expect(all.dataDateLabel, '2026-12-26');
    });
  });
}

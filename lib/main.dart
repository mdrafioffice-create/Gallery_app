import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setPreferredOrientations([
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  runApp(const PixelDashApp());
}

class PixelDashApp extends StatelessWidget {
  const PixelDashApp({super.key});
  @override
  Widget build(BuildContext context) {
    return const MaterialApp(
      title: 'Pixel Dash',
      debugShowCheckedModeBanner: false,
      home: GamePage(),
    );
  }
}

// ---------------------------------------------------------------- levels

// Legend:  X ground   = breakable brick   o coin   G grow berry   T throw gem
//          E enemy   P player start   F flag.  Ground gaps are 2 tiles (fair to clear).
// Design rule so the player is never stuck: the two rows just above the
// ground (5 and 6) hold NO bricks, so there is always a clear corridor to run
// and jump through. Bricks only float at rows 1-4 (coins to grab / break).
// Ground gaps are a fair 2 tiles.
const levels = <List<String>>[
  [
    '                                                                      ',
    '                                                                      ',
    '              o                             o o o                     ',
    '           ==o==            ===             =====                     ',
    '                      ===           ==o==                             ',
    '       G       o                                     o       o        ',
    '  P        o     E       o      E         o      E        o         F  ',
    'XXXXXXXXXXXXX  XXXXXXXXXXXXX  XXXXXXXXXXXX  XXXXXXXXXXXX  XXXXXXXXXXXXXX',
  ],
  [
    '                                                                              ',
    '         o o                              o o o                                ',
    '        =====          ==o==                               ==o==               ',
    '                              ===o===                                          ',
    '      o          ooo                      o           o                        ',
    '    T      o        G          o      o        o           o          o        ',
    ' P     E        o        E          o       E        o        E             F  ',
    'XXXXXXXXXX  XXXXXXXXXX  XXXXXXXXXXXX  XXXXXXXXXX  XXXXXXXXXX  XXXXXXXXXXXXXXXXXX ',
  ],
  [
    '                                                                                  ',
    '            o o o                            o o                                   ',
    '           =======             ==o==         =====                                 ',
    '                       ooo              ===o===             ==o==                  ',
    '      o        o                 o            o          o               o         ',
    '   G       o      G        o          o            o          T       o        o   ',
    ' P       o   E            o        o          E          o          o   E        F ',
    'XXXXXXXXXXX  XXXXXXXXX  XXXXXXXXXXX  XXXXXXXXX  XXXXXXXXXXX  XXXXXXXXX  XXXXXXXXXXXXX',
  ],
  [
    '                                                                                      ',
    '      o o         ==o==                          o o o             ==o==               ',
    '     =====                    ===              =======                                 ',
    '                 ooo                   ===o===                  ==o===                 ',
    '   o      o              o            o            o                 o          o      ',
    '  G    T       o   G         o            o   T        o        o          o        o  ',
    ' P      o   E           o          o       E           o         o    E        o     F ',
    'XXXXXXXXX  XXXXXXXXXX  XXXXXXXXX  XXXXXXXXXX  XXXXXXXXX  XXXXXXXXXX  XXXXXXXXX  XXXXXXXX ',
  ],
];

// ---------------------------------------------------------------- model

enum Phase { ready, playing, dead, levelDone, won }

class Enemy {
  Enemy(this.x, this.y);
  double x, y;
  double vx = -70;
  bool dead = false;
  double deadT = 0;
}

class Coin {
  Coin(this.x, this.y);
  final double x, y;
  bool taken = false;
  double spin = 0;
}

class BrickBreak {
  BrickBreak(this.x, this.y);
  final double x, y;
  double age = 0;
}

class Power {
  Power(this.x, this.y, this.kind); // kind 0 = grow, 1 = throw
  double x, y;
  final int kind;
  bool taken = false;
  double bob = 0;
}

class Shot {
  Shot(this.x, this.y, this.vx);
  double x, y, vx;
  double vy = -120;
  double life = 0;
  bool dead = false;
}

class GamePage extends StatefulWidget {
  const GamePage({super.key});
  @override
  State<GamePage> createState() => _GamePageState();
}

class _GamePageState extends State<GamePage>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  Duration _last = Duration.zero;
  Size size = Size.zero;

  Phase phase = Phase.ready;
  int level = 0;
  int lives = 3;
  int coins = 0;
  int best = 0;

  // world
  double tile = 48;
  int rows = 8;
  int cols = 0;
  late List<String> grid;
  final List<Enemy> enemies = [];
  final List<Coin> coinList = [];
  final List<BrickBreak> bricks = [];
  final List<Power> powers = [];
  final List<Shot> shots = [];
  double flagX = 0;
  double cameraX = 0;

  // player
  double px = 0, py = 0, vx = 0, vy = 0;
  bool onGround = false;
  bool facingRight = true;
  double animT = 0;
  double hurtFlash = 0;
  double winT = 0;
  double coyote = 0;
  double jumpBuffer = 0;
  int power = 0; // 0 small, 1 big, 2 throw
  double invuln = 0;
  double throwCd = 0;

  // input
  final Map<int, String> _pointers = {};
  bool get leftHeld => _pointers.containsValue('left');
  bool get rightHeld => _pointers.containsValue('right');
  bool _jumpHeld = false;

  double get pw => tile * (power >= 1 ? 0.7 : 0.62);
  double get ph => tile * (power >= 1 ? 1.02 : 0.78);
  double get w => size.width;
  double get h => size.height;
  double get levelW => cols * tile;

  static const gravity = 2500.0;
  static const moveSpeed = 280.0;
  static const jumpVel = -1000.0;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick)..start();
    SharedPreferences.getInstance().then((p) {
      if (mounted) setState(() => best = p.getInt('best') ?? 0);
    });
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  void _loadLevel(int i) {
    final raw = levels[i];
    final maxLen = raw.map((r) => r.length).reduce(max);
    grid = raw.map((r) => r.padRight(maxLen, ' ')).toList();
    rows = grid.length;
    cols = maxLen;
    enemies.clear();
    coinList.clear();
    bricks.clear();
    powers.clear();
    shots.clear();
    flagX = (maxLen - 1) * tile;
    for (int r = 0; r < rows; r++) {
      for (int c = 0; c < cols; c++) {
        final ch = grid[r][c];
        final x = c * tile, y = r * tile;
        if (ch == 'P') {
          px = x;
          py = y;
          vx = 0;
          vy = 0;
        } else if (ch == 'E') {
          enemies.add(Enemy(x, y));
        } else if (ch == 'o') {
          coinList.add(Coin(x + tile * 0.5, y + tile * 0.5));
        } else if (ch == 'G') {
          powers.add(Power(x + tile * 0.5, y + tile * 0.5, 0));
        } else if (ch == 'T') {
          powers.add(Power(x + tile * 0.5, y + tile * 0.5, 1));
        } else if (ch == 'F') {
          flagX = x;
        }
      }
    }
    cameraX = 0;
    facingRight = true;
  }

  bool _solidAt(double x, double y) {
    if (x < 0) return true;
    final c = (x / tile).floor();
    final r = (y / tile).floor();
    if (r < 0) return false;
    if (r >= rows || c < 0 || c >= cols) return false;
    final ch = grid[r][c];
    return ch == 'X' || ch == '=';
  }

  bool _rectSolid(double left, double top, double width, double height) {
    for (double x = left; x <= left + width; x += tile * 0.5) {
      for (double y = top; y <= top + height; y += tile * 0.5) {
        if (_solidAt(x, y)) return true;
      }
      if (_solidAt(x, top + height)) return true;
    }
    for (double y = top; y <= top + height; y += tile * 0.5) {
      if (_solidAt(left + width, y)) return true;
    }
    return false;
  }

  void _onTick(Duration elapsed) {
    double dt = (elapsed - _last).inMicroseconds / 1e6;
    _last = elapsed;
    if (dt > 1 / 30) dt = 1 / 30;
    if (size == Size.zero) return;
    setState(() => _update(dt));
  }

  void _startLevel() {
    tile = h / (rows == 0 ? 8 : 8);
    tile = h / 8;
    _loadLevel(level);
    phase = Phase.playing;
  }

  void _update(double dt) {
    animT += dt;
    if (hurtFlash > 0) hurtFlash = max(0, hurtFlash - dt * 2);
    for (final c in coinList) {
      c.spin += dt * 6;
    }
    for (final b in bricks) {
      b.age += dt;
    }
    bricks.removeWhere((b) => b.age > 0.5);

    if (phase == Phase.levelDone) {
      winT += dt;
      return;
    }
    if (phase != Phase.playing) return;

    // horizontal input — keep momentum in the air so jumps carry across gaps
    double target = 0;
    if (leftHeld) target -= moveSpeed;
    if (rightHeld) target += moveSpeed;
    if (target != 0) {
      vx += (target - vx) * min(1.0, dt * (onGround ? 20 : 12));
      facingRight = target > 0;
    } else {
      vx += (0 - vx) * min(1.0, dt * (onGround ? 18 : 2.0));
    }

    // gravity
    vy += gravity * dt;
    if (vy > 1400) vy = 1400;

    // move X then resolve
    px += vx * dt;
    if (_rectSolid(px, py, pw, ph)) {
      // step back until clear
      final dir = vx > 0 ? -1 : 1;
      while (_rectSolid(px, py, pw, ph)) {
        px += dir.toDouble();
      }
      vx = 0;
    }
    if (px < 0) px = 0;

    // move Y then resolve
    py += vy * dt;
    onGround = false;
    if (_rectSolid(px, py, pw, ph)) {
      if (vy < 0) _tryBreakAbove(); // head-bonk breaks brick blocks
      final dir = vy > 0 ? -1 : 1;
      int guard = 0;
      while (_rectSolid(px, py, pw, ph) && guard++ < 300) {
        py += dir.toDouble();
      }
      if (vy > 0) onGround = true;
      vy = 0;
    }

    // variable jump height: cut upward speed if released
    if (!_jumpHeld && vy < -300) vy = -300;

    // robust grounded probe + coyote time + jump buffer so move+jump always works
    final probe = _solidAt(px + 3, py + ph + 2) ||
        _solidAt(px + pw - 3, py + ph + 2) ||
        _solidAt(px + pw / 2, py + ph + 2);
    if (probe) onGround = true;
    coyote = onGround ? 0.1 : max(0, coyote - dt);
    jumpBuffer = max(0, jumpBuffer - dt);
    if (jumpBuffer > 0 && coyote > 0 && vy >= -1) {
      vy = jumpVel;
      onGround = false;
      coyote = 0;
      jumpBuffer = 0;
    }

    // fell in a pit
    if (py > rows * tile + tile * 2) {
      _hurt(fell: true);
      return;
    }

    if (invuln > 0) invuln = max(0, invuln - dt);
    if (throwCd > 0) throwCd = max(0, throwCd - dt);

    // camera
    cameraX = (px + pw / 2 - w * 0.4).clamp(0, max(0.0, levelW - w));

    // coins
    for (final c in coinList) {
      if (c.taken) continue;
      if ((c.x - (px + pw / 2)).abs() < tile * 0.6 &&
          (c.y - (py + ph / 2)).abs() < tile * 0.6) {
        c.taken = true;
        coins++;
        HapticFeedback.selectionClick();
      }
    }

    // power-ups
    for (final p in powers) {
      if (p.taken) continue;
      if ((p.x - (px + pw / 2)).abs() < tile * 0.6 &&
          (p.y - (py + ph / 2)).abs() < tile * 0.75) {
        p.taken = true;
        HapticFeedback.mediumImpact();
        if (p.kind == 0) {
          if (power < 1) {
            _setPower(1);
          } else {
            coins += 5;
          }
        } else {
          _setPower(2);
        }
      }
    }
    powers.removeWhere((p) => p.taken);

    // thrown energy shots
    for (final s in shots) {
      s.life += dt;
      s.x += s.vx * dt;
      s.vy += gravity * 0.5 * dt;
      s.y += s.vy * dt;
      if (_solidAt(s.x, s.y + tile * 0.12) && s.vy > 0) s.vy = -tile * 7;
      if (_solidAt(s.x + (s.vx > 0 ? tile * 0.12 : -tile * 0.12), s.y)) s.dead = true;
      if (s.life > 2.5) s.dead = true;
      for (final e in enemies) {
        if (e.dead) continue;
        if ((e.x + tile * 0.35 - s.x).abs() < tile * 0.42 &&
            (e.y + tile * 0.35 - s.y).abs() < tile * 0.42) {
          e.dead = true;
          s.dead = true;
          coins += 2;
        }
      }
    }
    shots.removeWhere((s) => s.dead);

    // enemies
    for (final e in enemies) {
      if (e.dead) {
        e.deadT += dt;
        continue;
      }
      _updateEnemy(e, dt);
      // overlap with player?
      final ew = tile * 0.7, eh = tile * 0.7;
      final overlap = px < e.x + ew &&
          px + pw > e.x &&
          py < e.y + eh &&
          py + ph > e.y;
      if (overlap) {
        final stomp = vy > 0 && (py + ph) - e.y < tile * 0.5;
        if (stomp) {
          e.dead = true;
          vy = jumpVel * 0.6;
          coins += 2;
          HapticFeedback.mediumImpact();
        } else if (invuln <= 0) {
          _hurt();
          return;
        }
      }
    }
    enemies.removeWhere((e) => e.dead && e.deadT > 0.5);

    // reached flag
    if (px + pw / 2 >= flagX) {
      phase = Phase.levelDone;
      winT = 0;
      HapticFeedback.mediumImpact();
      if (coins > best) {
        best = coins;
        SharedPreferences.getInstance().then((p) => p.setInt('best', best));
      }
    }
  }

  void _hurt({bool fell = false}) {
    // a power-up acts as a shield: lose the power instead of a life
    if (!fell && power > 0) {
      _setPower(power - 1);
      invuln = 1.5;
      hurtFlash = 0.6;
      HapticFeedback.heavyImpact();
      return;
    }
    lives--;
    hurtFlash = 1;
    power = 0;
    invuln = 0;
    HapticFeedback.heavyImpact();
    if (lives <= 0) {
      phase = Phase.dead;
      if (coins > best) {
        best = coins;
        SharedPreferences.getInstance().then((p) => p.setInt('best', best));
      }
    } else {
      _loadLevel(level); // respawn, keep lives & coins
    }
  }

  void _setPower(int p) {
    final oldPh = ph, oldPw = pw;
    power = p.clamp(0, 2);
    py -= (ph - oldPh); // keep feet planted as size changes
    px -= (pw - oldPw) / 2;
    int guard = 0;
    while (_rectSolid(px, py, pw, ph) && guard++ < 220) {
      py -= 1;
    }
  }

  void _throw() {
    if (power < 2 || throwCd > 0) return;
    throwCd = 0.35;
    final dir = facingRight ? 1.0 : -1.0;
    shots.add(Shot(px + pw / 2 + dir * pw * 0.6, py + ph * 0.35, dir * 430));
  }

  void _tryBreakAbove() {
    final topY = py - 1;
    final row = (topY / tile).floor();
    if (row < 0 || row >= rows) return;
    final colsHit = <int>{
      (px / tile).floor(),
      ((px + pw / 2) / tile).floor(),
      ((px + pw) / tile).floor(),
    };
    bool broke = false;
    for (final c in colsHit) {
      if (c < 0 || c >= cols) continue;
      if (grid[row][c] == '=') {
        grid[row] = grid[row].replaceRange(c, c + 1, ' ');
        bricks.add(BrickBreak(c * tile + tile / 2, row * tile + tile / 2));
        coins += 3;
        broke = true;
      }
    }
    if (broke) {
      vy = 120; // bounce the head back down a touch
      HapticFeedback.mediumImpact();
    }
  }

  void _updateEnemy(Enemy e, double dt) {
    final t = tile;
    e.x += e.vx * dt;
    final midY = e.y + t * 0.36;
    // bounce off walls
    final aheadX = e.vx > 0 ? e.x + t * 0.7 : e.x;
    if (_solidAt(aheadX, midY)) {
      e.vx = -e.vx;
      e.x += e.vx * dt * 2;
    }
    // settle on the ground (or fall)
    final footY = e.y + t * 0.72;
    final grounded = _solidAt(e.x + t * 0.35, footY + 2);
    if (grounded) {
      final groundTop = ((footY + 2) / t).floor() * t;
      e.y = groundTop - t * 0.72;
      // turn at a ledge so it doesn't walk off
      final aheadFoot = e.vx > 0 ? e.x + t * 0.62 : e.x + t * 0.08;
      if (!_solidAt(aheadFoot, footY + t * 0.4)) {
        e.vx = -e.vx;
      }
    } else {
      e.y += 420 * dt;
    }
    if (e.y > rows * t + t * 2) e.dead = true;
  }

  void _advance() {
    if (level + 1 < levels.length) {
      level++;
      _loadLevel(level);
      phase = Phase.playing;
    } else {
      phase = Phase.won;
    }
  }

  // ------------------------------------------------- input handling

  void _down(PointerDownEvent e) {
    final zone = _zoneFor(e.localPosition);
    if (phase == Phase.ready) {
      level = 0;
      lives = 3;
      coins = 0;
      power = 0;
      invuln = 0;
      _startLevel();
      return;
    }
    if (phase == Phase.dead || phase == Phase.won) {
      phase = Phase.ready;
      return;
    }
    if (phase == Phase.levelDone) {
      if (winT > 0.6) _advance();
      return;
    }
    // playing
    _pointers[e.pointer] = zone;
    if (zone == 'jump') {
      _jumpHeld = true;
      jumpBuffer = 0.14; // buffered; the update loop fires it when grounded
    } else if (zone == 'throw') {
      _throw();
    }
  }

  void _move(PointerMoveEvent e) {
    if (phase != Phase.playing) return;
    if (_pointers.containsKey(e.pointer) && _pointers[e.pointer] != 'jump') {
      _pointers[e.pointer] = _zoneFor(e.localPosition);
    }
  }

  void _up(PointerUpEvent e) {
    if (_pointers[e.pointer] == 'jump') _jumpHeld = false;
    _pointers.remove(e.pointer);
  }

  String _zoneFor(Offset p) {
    if (jumpRect.contains(p)) return 'jump';
    if (power >= 2 && throwRect.contains(p)) return 'throw';
    if (leftRect.contains(p)) return 'left';
    if (rightRect.contains(p)) return 'right';
    return 'none';
  }

  double get _btn => h * 0.26;
  Rect get leftRect =>
      Rect.fromLTWH(w * 0.02, h - _btn - 12, _btn, _btn);
  Rect get rightRect =>
      Rect.fromLTWH(w * 0.02 + _btn + 10, h - _btn - 12, _btn, _btn);
  Rect get jumpRect =>
      Rect.fromLTWH(w - _btn - w * 0.02, h - _btn - 12, _btn, _btn);
  Rect get throwRect =>
      Rect.fromLTWH(w - 2 * _btn - 10 - w * 0.02, h - _btn - 12, _btn, _btn);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF4FC3F7),
      body: LayoutBuilder(
        builder: (context, constraints) {
          size = constraints.biggest;
          if (cols == 0) {
            tile = h / 8;
            _loadLevel(0);
          }
          return Listener(
            onPointerDown: _down,
            onPointerMove: _move,
            onPointerUp: _up,
            onPointerCancel: (e) {
              if (_pointers[e.pointer] == 'jump') _jumpHeld = false;
              _pointers.remove(e.pointer);
            },
            child: CustomPaint(size: size, painter: GamePainter(this)),
          );
        },
      ),
    );
  }
}

// ---------------------------------------------------------------- painter

class GamePainter extends CustomPainter {
  GamePainter(this.g);
  final _GamePageState g;

  @override
  void paint(Canvas canvas, Size size) {
    final w = g.w, h = g.h;
    if (w == 0 || g.cols == 0) return;
    final tile = g.tile;

    // classic bright arcade sky
    canvas.drawRect(Rect.fromLTWH(0, 0, w, h), Paint()..color = const Color(0xFF5C94FC));

    // far rounded hills
    final hill = Paint()..color = const Color(0xFF3FA34D);
    for (int i = 0; i < 8; i++) {
      final cx = (i * w * 0.34 - g.cameraX * 0.4) % (w * 1.9) - w * 0.3;
      canvas.drawCircle(Offset(cx, h), tile * 2.4, hill);
      canvas.drawCircle(Offset(cx + tile * 1.3, h), tile * 1.7, hill);
    }
    // bushes nearer the ground
    final bush = Paint()..color = const Color(0xFF2E9E3F);
    for (int i = 0; i < 7; i++) {
      final cx = (i * w * 0.4 - g.cameraX * 0.7) % (w * 2.0) - w * 0.3;
      final by = h - tile * 0.4;
      for (final dx in [-0.6, 0.0, 0.6]) {
        canvas.drawCircle(Offset(cx + dx * tile, by), tile * 0.5, bush);
      }
      canvas.drawCircle(Offset(cx, by - tile * 0.2), tile * 0.6, bush);
    }
    // blocky clouds
    final cloud = Paint()..color = Colors.white;
    for (int i = 0; i < 6; i++) {
      final cx = (i * w * 0.42 - g.cameraX * 0.25) % (w * 1.7) - w * 0.3;
      final cy = h * (0.12 + 0.08 * (i % 3));
      canvas.drawCircle(Offset(cx, cy), tile * 0.44, cloud);
      canvas.drawCircle(Offset(cx + tile * 0.5, cy - tile * 0.18), tile * 0.55, cloud);
      canvas.drawCircle(Offset(cx + tile, cy), tile * 0.44, cloud);
      canvas.drawRect(
          Rect.fromLTWH(cx, cy, tile, tile * 0.44), cloud);
    }

    canvas.save();
    canvas.translate(-g.cameraX, 0);

    // tiles (only visible columns)
    final c0 = (g.cameraX / tile).floor().clamp(0, g.cols - 1);
    final c1 = ((g.cameraX + w) / tile).ceil().clamp(0, g.cols);
    for (int r = 0; r < g.rows; r++) {
      for (int c = c0; c < c1; c++) {
        final ch = g.grid[r][c];
        final x = c * tile, y = r * tile;
        if (ch == 'X') {
          _ground(canvas, x, y, tile, r > 0 ? g.grid[r - 1][c] : ' ');
        } else if (ch == '=') {
          _platform(canvas, x, y, tile);
        }
      }
    }

    // flag
    _flag(canvas, g.flagX, tile);

    // coins
    for (final coin in g.coinList) {
      if (coin.taken) continue;
      final sq = (sin(coin.spin) * 0.5 + 0.5);
      final rw = tile * 0.22 * (0.4 + 0.6 * sq);
      canvas.drawOval(
          Rect.fromCenter(center: Offset(coin.x, coin.y), width: rw * 2, height: tile * 0.44),
          Paint()..color = const Color(0xFFFFA000));
      canvas.drawOval(
          Rect.fromCenter(center: Offset(coin.x, coin.y), width: rw * 1.3, height: tile * 0.3),
          Paint()..color = const Color(0xFFFFD54F));
    }

    // power-ups
    for (final p in g.powers) {
      if (p.taken) continue;
      final bob = sin(g.animT * 4 + p.x * 0.05) * tile * 0.08;
      _power(canvas, p.x, p.y + bob, tile, p.kind);
    }

    // enemies
    for (final e in g.enemies) {
      _enemy(canvas, e, tile);
    }

    // thrown energy shots
    for (final s in g.shots) {
      canvas.drawCircle(Offset(s.x, s.y), tile * 0.17,
          Paint()..color = const Color(0xFF00E5FF).withOpacity(0.35));
      canvas.drawCircle(Offset(s.x, s.y), tile * 0.1, Paint()..color = const Color(0xFF18FFFF));
      canvas.drawCircle(Offset(s.x - tile * 0.03, s.y - tile * 0.03), tile * 0.04,
          Paint()..color = Colors.white);
    }

    // player (blinks while briefly invulnerable)
    final blink = g.invuln > 0 && ((g.invuln * 12).floor() % 2 == 0);
    if (!blink) _hero(canvas, tile);

    // breaking brick bits
    for (final b in g.bricks) {
      _brickBits(canvas, b, tile);
    }

    canvas.restore();

    // HUD
    _hud(canvas);
    // controls
    if (g.phase == Phase.playing) _controls(canvas);

    if (g.hurtFlash > 0) {
      canvas.drawRect(Rect.fromLTWH(0, 0, w, h),
          Paint()..color = const Color(0xFFD50000).withOpacity(g.hurtFlash * 0.35));
    }

    if (g.phase == Phase.ready) _center(canvas, 'PIXEL DASH', 'Tap to start', true);
    if (g.phase == Phase.levelDone) {
      _center(canvas, 'Level ${g.level + 1} clear!',
          g.winT > 0.6 ? 'Tap to continue' : '', false);
    }
    if (g.phase == Phase.dead) {
      _center(canvas, 'Game Over', 'Coins: ${g.coins}   •   Tap to retry', false);
    }
    if (g.phase == Phase.won) {
      _center(canvas, 'You win! 🎉', 'Coins: ${g.coins}   •   Tap to play again', false);
    }
  }

  void _ground(Canvas c, double x, double y, double t, String above) {
    final top = above != 'X';
    // brick block
    c.drawRect(Rect.fromLTWH(x, y, t, t), Paint()..color = const Color(0xFFC1662F));
    final mortar = Paint()
      ..color = const Color(0xFF7A3B18)
      ..style = PaintingStyle.stroke
      ..strokeWidth = max(1.0, t * 0.03);
    // two brick rows, offset like real brickwork
    final rowH = t / 2;
    for (int r = 0; r < 2; r++) {
      final ry = y + r * rowH;
      c.drawLine(Offset(x, ry), Offset(x + t, ry), mortar);
      final off = r.isEven ? 0.0 : t * 0.5;
      c.drawLine(Offset(x + off, ry), Offset(x + off, ry + rowH), mortar);
      final off2 = (off + t * 0.5) % t;
      if (off2 > 0) c.drawLine(Offset(x + off2, ry), Offset(x + off2, ry + rowH), mortar);
    }
    c.drawRect(Rect.fromLTWH(x, y, t, t), mortar);
    // subtle top highlight
    c.drawRect(Rect.fromLTWH(x, y, t, t * 0.08),
        Paint()..color = const Color(0x33FFFFFF));
    if (top) {
      c.drawRect(Rect.fromLTWH(x, y, t, t * 0.22),
          Paint()..color = const Color(0xFF5BB543));
      c.drawRect(Rect.fromLTWH(x, y + t * 0.22, t, t * 0.05),
          Paint()..color = const Color(0xFF3E8E2E));
    }
  }

  void _platform(Canvas c, double x, double y, double t) {
    // breakable brick block (full tile)
    c.drawRect(Rect.fromLTWH(x, y, t, t), Paint()..color = const Color(0xFFCE8A4E));
    final mortar = Paint()
      ..color = const Color(0xFF8A5523)
      ..style = PaintingStyle.stroke
      ..strokeWidth = max(1.0, t * 0.035);
    final rowH = t / 2;
    for (int r = 0; r < 2; r++) {
      final ry = y + r * rowH;
      c.drawLine(Offset(x, ry), Offset(x + t, ry), mortar);
      final off = r.isEven ? t * 0.5 : 0.0;
      c.drawLine(Offset(x + off, ry), Offset(x + off, ry + rowH), mortar);
    }
    // highlight so it reads as a hittable block
    c.drawRect(Rect.fromLTWH(x, y, t, t * 0.1), Paint()..color = const Color(0x44FFFFFF));
    c.drawRect(Rect.fromLTWH(x, y, t, t), mortar);
  }

  void _brickBits(Canvas c, BrickBreak b, double t) {
    final k = b.age / 0.5;
    final a = (1 - k).clamp(0.0, 1.0);
    final p = Paint()..color = const Color(0xFFCE8A4E).withOpacity(a);
    final s = t * 0.18;
    for (final dir in [
      Offset(-1, -1.6),
      Offset(1, -1.6),
      Offset(-1, -0.6),
      Offset(1, -0.6),
    ]) {
      final px2 = b.x + dir.dx * t * 0.5 * k;
      final py2 = b.y + dir.dy * t * k + t * k * k * 1.2;
      c.drawRect(Rect.fromCenter(center: Offset(px2, py2), width: s, height: s), p);
    }
  }

  void _flag(Canvas c, double fx, double t) {
    final groundY = (g.rows - 1) * t;
    // base block
    c.drawRect(Rect.fromLTWH(fx - t * 0.3, groundY - t * 0.5, t * 0.6, t * 0.5),
        Paint()..color = const Color(0xFF2E7D32));
    // pole
    c.drawRect(Rect.fromLTWH(fx - t * 0.05, t * 0.8, t * 0.1, groundY - t * 1.3),
        Paint()..color = const Color(0xFFBDBDBD));
    c.drawCircle(Offset(fx, t * 0.8), t * 0.16, Paint()..color = const Color(0xFFFFD54F));
    // triangular flag
    final path = Path()
      ..moveTo(fx + t * 0.05, t * 1.0)
      ..lineTo(fx + t * 0.95, t * 1.35)
      ..lineTo(fx + t * 0.05, t * 1.7)
      ..close();
    c.drawPath(path, Paint()..color = const Color(0xFFE53935));
    c.drawPath(path, Paint()..color = const Color(0xFFB71C1C)..style = PaintingStyle.stroke..strokeWidth = 2);
  }

  void _enemy(Canvas c, Enemy e, double t) {
    final cx = e.x + t * 0.35;
    final flat = e.dead ? 0.4 : 1.0;
    final cy = e.y + t * 0.36 + (e.dead ? t * 0.2 : 0);
    final rw = t * 0.33;
    final rh = t * 0.3 * flat;
    // feet
    if (!e.dead) {
      final sw = sin(g.animT * 14) * t * 0.06;
      c.drawOval(Rect.fromCenter(center: Offset(cx - t * 0.14 + sw, cy + rh), width: t * 0.14, height: t * 0.1),
          Paint()..color = const Color(0xFF4E342E));
      c.drawOval(Rect.fromCenter(center: Offset(cx + t * 0.14 - sw, cy + rh), width: t * 0.14, height: t * 0.1),
          Paint()..color = const Color(0xFF4E342E));
    }
    // body
    c.drawOval(Rect.fromCenter(center: Offset(cx, cy), width: rw * 2, height: rh * 2),
        Paint()..color = const Color(0xFF7E57C2));
    c.drawOval(Rect.fromCenter(center: Offset(cx, cy + rh * 0.3), width: rw * 1.3, height: rh),
        Paint()..color = const Color(0xFF9575CD));
    if (!e.dead) {
      // angry eyes
      for (final sx in [-1.0, 1.0]) {
        c.drawCircle(Offset(cx + sx * rw * 0.4, cy - rh * 0.3), rw * 0.22, Paint()..color = Colors.white);
        c.drawCircle(Offset(cx + sx * rw * 0.4 + (e.vx > 0 ? 2 : -2), cy - rh * 0.3), rw * 0.11, Paint()..color = Colors.black);
      }
      c.drawLine(Offset(cx - rw * 0.6, cy - rh * 0.7), Offset(cx - rw * 0.15, cy - rh * 0.45),
          Paint()..color = Colors.black..strokeWidth = 2);
      c.drawLine(Offset(cx + rw * 0.6, cy - rh * 0.7), Offset(cx + rw * 0.15, cy - rh * 0.45),
          Paint()..color = Colors.black..strokeWidth = 2);
    } else {
      c.drawLine(Offset(cx - rw * 0.3, cy - rh * 0.2), Offset(cx - rw * 0.1, cy),
          Paint()..color = Colors.black..strokeWidth = 2);
      c.drawLine(Offset(cx + rw * 0.3, cy - rh * 0.2), Offset(cx + rw * 0.1, cy),
          Paint()..color = Colors.black..strokeWidth = 2);
    }
  }

  void _power(Canvas c, double x, double y, double t, int kind) {
    final r = t * 0.3;
    final glow = 0.5 + 0.5 * sin(g.animT * 6).abs();
    if (kind == 0) {
      // Grow Berry — green glowing orb with a leaf
      c.drawCircle(Offset(x, y), r * 1.3, Paint()..color = const Color(0xFF66BB6A).withOpacity(0.3 * glow));
      c.drawCircle(Offset(x, y), r, Paint()..color = const Color(0xFF2E7D32));
      c.drawCircle(Offset(x, y), r * 0.78, Paint()..color = const Color(0xFF66BB6A));
      c.drawCircle(Offset(x - r * 0.3, y - r * 0.3), r * 0.22, Paint()..color = Colors.white.withOpacity(0.8));
      // leaf
      final leaf = Path()
        ..moveTo(x, y - r)
        ..quadraticBezierTo(x + r * 0.5, y - r * 1.4, x + r * 0.1, y - r * 1.7)
        ..quadraticBezierTo(x - r * 0.2, y - r * 1.3, x, y - r)
        ..close();
      c.drawPath(leaf, Paint()..color = const Color(0xFF43A047));
    } else {
      // Power Gem — cyan diamond with a spark
      c.drawCircle(Offset(x, y), r * 1.3, Paint()..color = const Color(0xFF00E5FF).withOpacity(0.3 * glow));
      final gem = Path()
        ..moveTo(x, y - r)
        ..lineTo(x + r * 0.8, y)
        ..lineTo(x, y + r)
        ..lineTo(x - r * 0.8, y)
        ..close();
      c.drawPath(gem, Paint()..color = const Color(0xFF00B8D4));
      final gem2 = Path()
        ..moveTo(x, y - r * 0.6)
        ..lineTo(x + r * 0.45, y)
        ..lineTo(x, y + r * 0.6)
        ..lineTo(x - r * 0.45, y)
        ..close();
      c.drawPath(gem2, Paint()..color = const Color(0xFF84FFFF));
      c.drawCircle(Offset(x - r * 0.2, y - r * 0.2), r * 0.12, Paint()..color = Colors.white);
    }
  }

  // Original gnome hero, shaded to read as a 3D-rendered character.
  void _hero(Canvas c, double t) {
    final cx = g.px + g.pw / 2;
    final w = g.pw, hh = g.ph;
    final moving = (g.vx).abs() > 20 && g.onGround;
    final legSwing = moving ? sin(g.animT * 16) * w * 0.16 : 0.0;

    c.save();
    c.translate(cx, g.py + hh / 2);
    if (!g.facingRight) c.scale(-1, 1);

    RRect rr(double x, double y, double ww, double hgt, double r) =>
        RRect.fromRectAndRadius(
            Rect.fromCenter(center: Offset(x, y), width: ww, height: hgt),
            Radius.circular(r));
    // radial shade: a sphere-like fill (light top-left)
    Paint sphere(Offset ctr, double rad, Color base) => Paint()
      ..shader = RadialGradient(
        center: const Alignment(-0.4, -0.5),
        radius: 1.0,
        colors: [
          Color.lerp(base, Colors.white, 0.45)!,
          base,
          Color.lerp(base, Colors.black, 0.3)!,
        ],
        stops: const [0.0, 0.55, 1.0],
      ).createShader(Rect.fromCircle(center: ctr, radius: rad));

    // ground shadow
    c.drawOval(
        Rect.fromCenter(center: Offset(0, hh * 0.52), width: w * 1.1, height: hh * 0.13),
        Paint()..color = Colors.black.withOpacity(0.22));

    // legs (green) + boots (brown)
    final pant = const Color(0xFF4CAF50);
    final boot = const Color(0xFF5D4037);
    for (final s in [1.0, -1.0]) {
      final lx = s * w * 0.2 + (s > 0 ? legSwing : -legSwing);
      c.drawRRect(rr(lx, hh * 0.34, w * 0.2, hh * 0.22, w * 0.08),
          sphere(Offset(lx, hh * 0.34), w * 0.2, pant));
      c.drawOval(
          Rect.fromCenter(center: Offset(lx + w * 0.06, hh * 0.47), width: w * 0.28, height: hh * 0.14),
          sphere(Offset(lx, hh * 0.47), w * 0.2, boot));
    }

    // torso — cream shirt
    final torso = Rect.fromCenter(center: Offset(0, hh * 0.16), width: w * 0.98, height: hh * 0.46);
    c.drawRRect(RRect.fromRectAndRadius(torso, Radius.circular(w * 0.28)),
        sphere(torso.center, w * 0.6, const Color(0xFFD7CCC8)));
    // brown vest (two panels, open V at the chest)
    final vest = const Color(0xFF6D4C41);
    final vp = sphere(Offset(0, hh * 0.18), w * 0.6, vest);
    c.drawPath(
        Path()
          ..moveTo(-w * 0.49, hh * -0.05)
          ..lineTo(-w * 0.12, hh * 0.02)
          ..lineTo(-w * 0.12, hh * 0.4)
          ..lineTo(-w * 0.49, hh * 0.4)
          ..close(),
        vp);
    c.drawPath(
        Path()
          ..moveTo(w * 0.49, hh * -0.05)
          ..lineTo(w * 0.12, hh * 0.02)
          ..lineTo(w * 0.12, hh * 0.4)
          ..lineTo(w * 0.49, hh * 0.4)
          ..close(),
        vp);
    // belt + buckle
    c.drawRRect(rr(0, hh * 0.3, w * 0.98, hh * 0.09, 3),
        Paint()..color = const Color(0xFF3E2723));
    c.drawRRect(rr(0, hh * 0.3, w * 0.18, hh * 0.1, 2),
        Paint()..color = const Color(0xFFFFC107));

    // head
    final headR = w * 0.48;
    final headC = Offset(0, -hh * 0.2);
    c.drawCircle(headC, headR, sphere(headC, headR, const Color(0xFFE8B98F)));
    // ears
    for (final s in [-1.0, 1.0]) {
      c.drawCircle(Offset(s * headR * 0.95, headC.dy + headR * 0.15), headR * 0.2,
          sphere(Offset(s * headR * 0.95, headC.dy), headR * 0.2, const Color(0xFFE0A87E)));
    }
    // rounded nose
    c.drawCircle(Offset(headR * 0.1, headC.dy + headR * 0.28), headR * 0.22,
        sphere(Offset(headR * 0.1, headC.dy + headR * 0.28), headR * 0.22, const Color(0xFFE6A77E)));
    // eyes
    for (final s in [-1.0, 1.0]) {
      final ex = s * headR * 0.36, ey = headC.dy - headR * 0.02;
      c.drawCircle(Offset(ex, ey), headR * 0.24, Paint()..color = Colors.white);
      c.drawCircle(Offset(ex + headR * 0.08, ey + headR * 0.02), headR * 0.12, Paint()..color = const Color(0xFF3E2723));
      c.drawCircle(Offset(ex + headR * 0.11, ey - headR * 0.02), headR * 0.04, Paint()..color = Colors.white);
    }
    // rosy cheeks + smile
    for (final s in [-1.0, 1.0]) {
      c.drawCircle(Offset(s * headR * 0.6, headC.dy + headR * 0.35), headR * 0.14,
          Paint()..color = const Color(0x55E57373));
    }
    c.drawArc(
        Rect.fromCenter(center: Offset(headR * 0.05, headC.dy + headR * 0.45), width: headR * 0.5, height: headR * 0.4),
        0.2, pi - 0.4, false,
        Paint()..color = const Color(0xFF5D4037)..style = PaintingStyle.stroke..strokeWidth = max(1.5, headR * 0.08));

    // green gnome cap: dome + folded brim + drooping tip with pom
    final capBase = const Color(0xFF43A047);
    c.drawCircle(Offset(0, headC.dy - headR * 0.45), headR * 0.98,
        sphere(Offset(0, headC.dy - headR * 0.45), headR * 0.98, capBase));
    // drooping tip
    c.drawCircle(Offset(headR * 0.85, headC.dy - headR * 1.0), headR * 0.34,
        sphere(Offset(headR * 0.85, headC.dy - headR * 1.0), headR * 0.34, capBase));
    c.drawCircle(Offset(headR * 1.08, headC.dy - headR * 0.78), headR * 0.2,
        Paint()..color = const Color(0xFFC8E6C9));
    // folded brim
    c.drawRRect(rr(0, headC.dy - headR * 0.48, headR * 2.15, headR * 0.44, headR * 0.22),
        sphere(Offset(0, headC.dy - headR * 0.48), headR * 1.0, const Color(0xFF2E7D32)));

    c.restore();
  }

  void _hud(Canvas c) {
    final h = g.h, w = g.w;
    _text(c, 'LVL ${g.level + 1}', h * 0.045, Offset(w * 0.03, h * 0.04), left: true);
    // coins
    c.drawCircle(Offset(w * 0.5 - h * 0.03, h * 0.06), h * 0.018, Paint()..color = const Color(0xFFFFD54F));
    _text(c, '${g.coins}', h * 0.05, Offset(w * 0.5, h * 0.06), left: true);
    // lives
    for (int i = 0; i < g.lives; i++) {
      final x = w - w * 0.03 - i * h * 0.06;
      c.drawCircle(Offset(x, h * 0.06), h * 0.02, Paint()..color = const Color(0xFFFF8F00));
      c.drawCircle(Offset(x + h * 0.006, h * 0.055), h * 0.006, Paint()..color = Colors.black);
    }
  }

  void _controls(Canvas c) {
    final o = Paint()..color = Colors.white.withOpacity(0.3);
    final icon = Paint()..color = Colors.white.withOpacity(0.9);
    final zones = [
      [g.leftRect, 'L'],
      [g.rightRect, 'R'],
      [g.jumpRect, 'J'],
    ];
    if (g.power >= 2) zones.add([g.throwRect, 'T']);
    for (final e in zones) {
      final r = e[0] as Rect;
      final isThrow = e[1] == 'T';
      c.drawRRect(RRect.fromRectAndRadius(r, Radius.circular(r.width * 0.3)),
          isThrow ? (Paint()..color = const Color(0xFF00B8D4).withOpacity(0.4)) : o);
      final cx = r.center.dx, cy = r.center.dy, s = r.width * 0.2;
      if (e[1] == 'L') {
        final p = Path()..moveTo(cx + s * 0.6, cy - s)..lineTo(cx - s * 0.6, cy)..lineTo(cx + s * 0.6, cy + s)..close();
        c.drawPath(p, icon);
      } else if (e[1] == 'R') {
        final p = Path()..moveTo(cx - s * 0.6, cy - s)..lineTo(cx + s * 0.6, cy)..lineTo(cx - s * 0.6, cy + s)..close();
        c.drawPath(p, icon);
      } else if (e[1] == 'J') {
        final p = Path()..moveTo(cx, cy - s)..lineTo(cx - s, cy + s * 0.5)..lineTo(cx + s, cy + s * 0.5)..close();
        c.drawPath(p, icon);
        _text(c, 'JUMP', r.height * 0.14, Offset(cx, cy + s * 1.2));
      } else {
        c.drawCircle(Offset(cx, cy - s * 0.2), s * 0.7, Paint()..color = const Color(0xFF18FFFF));
        c.drawCircle(Offset(cx - s * 0.2, cy - s * 0.4), s * 0.25, Paint()..color = Colors.white);
        _text(c, 'THROW', r.height * 0.13, Offset(cx, cy + s * 1.2));
      }
    }
  }

  void _center(Canvas c, String title, String sub, bool hero) {
    final w = g.w, h = g.h;
    c.drawRect(Rect.fromLTWH(0, 0, w, h), Paint()..color = Colors.black38);
    _text(c, title, h * 0.11, Offset(w / 2, h * 0.38));
    if (sub.isNotEmpty) _text(c, sub, h * 0.045, Offset(w / 2, h * 0.55));
    _text(c, g.best > 0 ? 'Best coins: ${g.best}' : '', h * 0.035, Offset(w / 2, h * 0.64),
        color: const Color(0xFFFFE082));
  }

  void _text(Canvas canvas, String s, double fontSize, Offset at,
      {Color color = Colors.white, bool left = false}) {
    final tp = TextPainter(
      text: TextSpan(
        text: s,
        style: TextStyle(
          fontSize: fontSize,
          color: color,
          fontWeight: FontWeight.w900,
          shadows: const [Shadow(color: Colors.black54, offset: Offset(2, 2), blurRadius: 3)],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, at - Offset(left ? 0 : tp.width / 2, tp.height / 2));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}

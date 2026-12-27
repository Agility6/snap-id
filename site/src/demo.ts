export {};

type Mode = 'playing' | 'paused' | 'manual';
type Flag = '' | 'pick' | 'reject';
type Point = { x: number; y: number };
type Frame = {
  button: HTMLButtonElement;
  stars: HTMLSpanElement;
  badge: HTMLElement;
  src: string;
  file: string;
  anchor: number;
  alt: string;
  rating: number;
  flag: Flag;
};
type Shot = {
  target: HTMLElement;
  cue: string;
  tip?: readonly [key: string, desktop: string, touch: string];
  ms: readonly [travel: number, settle: number, hold: number];
  at: Point;
  act?: () => void;
  inspect?: true;
};

function one<T extends Element = HTMLButtonElement>(selector: string, root: ParentNode = demo): T {
  const el = root.querySelector<T>(selector);
  if (!el) throw new Error(`demo: missing ${selector}`);
  return el;
}

const demo = one<HTMLElement>('#demo', document);
const stage = one<HTMLElement>('#stage');
const photo = one('#photo');
const full = one<HTMLImageElement>('#full', photo);
const previous = one<HTMLImageElement>('#previous-photo', photo);
const pause = one('#pause-tour');
const hint = one<HTMLElement>('#tour-hint');
const hintKey = one<HTMLElement>('kbd', hint);
const hintDesktop = one<HTMLElement>('.desktop', hint);
const hintTouch = one<HTMLElement>('.touch', hint);
const glass = one<HTMLElement>('#glass', photo);
const lens = one<HTMLImageElement>('img', glass);
const slogan = one('#slogan');
const fileName = one<HTMLElement>('#file');
const count = one<HTMLElement>('#count');
const prev = one('#prev');
const next = one('#next');
const strip = one<HTMLElement>('#strip');
const pick = one('#pick');
const reject = one('#reject');
const advance = one('#advance');
const announcement = one<HTMLElement>('#announcement');
const hands = one<HTMLElement>('#hands', stage);
const hand = one<HTMLElement>('.hand', hands);
const cue = one<HTMLSpanElement>('span', hand);
const stars = Array.from(one<HTMLElement>('#stars').querySelectorAll<HTMLButtonElement>(':scope > button'));
const reduced = matchMedia('(prefers-reduced-motion: reduce)');

const frames: Frame[] = Array.from(strip.querySelectorAll<HTMLButtonElement>(':scope > button'), (button): Frame => ({
  button,
  stars: one<HTMLSpanElement>('span', button),
  badge: one<HTMLElement>('b', button),
  src: button.dataset.src!,
  file: button.dataset.file!,
  anchor: Number(button.dataset.anchor),
  alt: one<HTMLImageElement>('img', button).alt,
  rating: 0,
  flag: '',
}));
const LENS_SCALE = 2.25;
const CENTER: Point = { x: 0.5, y: 0.5 };
const lamp: Point = { ...CENTER };
const START: Point = { x: 0.94, y: 0.22 };
const FLAGS: Record<Flag, { mark: string; word: string }> = {
  '': { mark: '', word: '未标记' },
  pick: { mark: '✓', word: '保留' },
  reject: { mark: '×', word: '剔除' },
};

let mode: Mode = 'manual';
let current = 0;
let zoom: Point | null = null;
let auto = false;
let keyboardMode = false;
let spaceHeld = false;
let aim: Point | null = null;

const describe = (f: Frame) => `${f.file}，${f.rating} 星，${FLAGS[f.flag].word}`;

function draw() {
  const f = frames[current];
  fileName.textContent = f.file;
  count.textContent = `${String(current + 1).padStart(2, '0')} / ${String(frames.length).padStart(2, '0')}`;
  prev.disabled = current === 0;
  next.disabled = current === frames.length - 1;
  frames.forEach((item, i) => {
    item.button.setAttribute('aria-current', String(i === current));
    item.button.setAttribute('aria-label', describe(item));
    item.button.dataset.flag = item.flag;
    item.stars.textContent = item.rating ? `★ ${item.rating}` : '';
    item.badge.textContent = FLAGS[item.flag].mark;
  });
  stars.forEach((star, i) => star.setAttribute('aria-pressed', String(i < f.rating)));
  pick.setAttribute('aria-pressed', String(f.flag === 'pick'));
  reject.setAttribute('aria-pressed', String(f.flag === 'reject'));
  slogan.setAttribute('aria-pressed', String(f.flag === 'pick'));
  if (mode === 'manual') announcement.textContent = describe(f);
}

function ensureInView(button: HTMLElement = frames[current].button) {
  const rect = button.getBoundingClientRect();
  const area = strip.getBoundingClientRect();
  if (rect.left < area.left + 4 || rect.right > area.right - 4)
    strip.scrollLeft += rect.left - area.left + (rect.width - area.width) / 2;
}

// All sources are 3:2. Match object-fit: cover and object-position: anchor 50%.
function cover(anchor: number) {
  const w = photo.clientWidth;
  const h = photo.clientHeight;
  const iw = Math.max(w, h * 1.5);
  const ih = iw / 1.5;
  return { w, h, iw, ih, cropX: (iw - w) * anchor, cropY: (ih - h) / 2 };
}

// Both tour clicks and the active lens share this point in the visible photo.
function positionLamp() {
  const { w, h, iw, ih, cropX, cropY } = cover(frames[0].anchor);
  lamp.x = (Number(photo.dataset.focusX) * iw - cropX) / w;
  lamp.y = (Number(photo.dataset.focusY) * ih - cropY) / h;
}

function focusAt(point: Point | null) {
  zoom = point;
  photo.setAttribute('aria-pressed', String(point !== null));
  if (!point) return;
  const { w, h, iw, cropX, cropY } = cover(frames[current].anchor);
  const d = glass.offsetWidth;
  const x = point.x * w;
  const y = point.y * h;
  const left = Math.max(6, Math.min(w - d - 6, x - d / 2));
  const top = Math.max(6, Math.min(h - d - 6, y - d / 2));
  glass.style.left = `${left + d / 2}px`;
  glass.style.top = `${top + d / 2}px`;
  lens.style.width = `${iw * LENS_SCALE}px`;
  lens.style.left = `${x - left - (x + cropX) * LENS_SCALE}px`;
  lens.style.top = `${y - top - (y + cropY) * LENS_SCALE}px`;
}

let ratingPulse: Animation | undefined;

function stopRatingPulse() {
  ratingPulse?.cancel();
  ratingPulse = undefined;
}

function select(i: number) {
  if (!frames[i]) return;
  stopRatingPulse();
  focusAt(null);
  if (mode === 'playing' && current !== i) {
    previous.src = full.src;
    previous.style.objectPosition = `${frames[current].anchor * 100}% 50%`;
    previous.animate([{ opacity: 1 }, { opacity: 0 }], { duration: 210, easing: 'ease-out' });
  }
  current = i;
  full.src = lens.src = frames[i].src;
  full.alt = frames[i].alt;
  photo.style.setProperty('--anchor', `${frames[i].anchor * 100}%`);
  draw();
  ensureInView();
  if (frames[i + 1]) new Image().src = frames[i + 1].src;
}

function edit(change: Partial<Pick<Frame, 'rating' | 'flag'>>) {
  const previousRating = frames[current].rating;
  Object.assign(frames[current], change);
  if (auto && current < frames.length - 1) return select(current + 1);
  draw();

  // Match RatingBar: only an upward edit on the same photo pulses, never a redraw.
  if (change.rating === undefined) return;
  stopRatingPulse();
  if (!reduced.matches && change.rating > previousRating) {
    ratingPulse = one<SVGElement>('svg', stars[change.rating - 1]).animate(
      [{ transform: 'scale(1)' }, { transform: 'scale(1.15)' }],
      { duration: 60, easing: 'ease-in-out', iterations: 2, direction: 'alternate' },
    );
  }
}

function setAdvance(on: boolean) {
  auto = on;
  advance.setAttribute('aria-pressed', String(on));
}

// Click actions, shared by pointer, keyboard and the tour.
const toggleRating = (n: number) => edit({ rating: frames[current].rating === n ? 0 : n });
const toggleFlag = (flag: Flag) => edit({ flag: frames[current].flag === flag ? '' : flag });

// Each action runs only after the tip reaches its live target and settles.
const shots: Shot[] = [
  { target: photo, cue: '', ms: [0, 0, 450], at: START,
    tip: ['空格', '按住放大路灯，松开还原', '点路灯放大，再点还原'] },
  { target: photo, cue: '看路灯', ms: [560, 90, 1080], at: lamp, act: () => focusAt(lamp), inspect: true },
  { target: photo, cue: '还原', ms: [0, 70, 200], at: lamp, act: () => focusAt(null) },
  { target: stars[3], cue: '打 4 星', ms: [450, 100, 450], at: CENTER, act: () => toggleRating(4),
    tip: ['4', '打 4 星，按 0 清除', '点第 4 颗星评分'] },
  { target: slogan, cue: '保留', ms: [470, 80, 500], at: { x: 0.93, y: 0.83 }, act: () => toggleFlag('pick'),
    tip: ['P', `保留 ${frames[0].file}`, '点标题保留这张'] },
  { target: frames[1].button, cue: '下一张', ms: [450, 100, 300], at: CENTER, act: () => select(1),
    tip: ['→', `对比 ${frames[1].file}`, '左滑看下一张'] },
  { target: reject, cue: '剔除', ms: [400, 100, 400], at: CENTER, act: () => toggleFlag('reject'),
    tip: ['X', '标记剔除，原片还在', '点剔除，原片还在'] },
  { target: frames[0].button, cue: '回看', ms: [450, 100, 200], at: CENTER, act: () => select(0),
    tip: ['←', `回看 ${frames[0].file}`, `点缩略图回看 ${frames[0].file}`] },
  { target: photo, cue: '', ms: [300, 0, 700], at: { x: 0.94, y: 0.67 } },
];

let step = 0;
let elapsed = 0;
let applied = false;
let lastTick = 0;
let raf = 0;
let onscreen = false;
let ready = false;

function point(target: Element, part: Point): Point {
  const area = stage.getBoundingClientRect();
  const rect = target.getBoundingClientRect();
  return { x: rect.left - area.left + rect.width * part.x, y: rect.top - area.top + rect.height * part.y };
}

function beginStep() {
  const { target, cue: text, tip, inspect } = shots[step];
  if (tip) {
    [hintKey.textContent, hintDesktop.textContent, hintTouch.textContent] = tip;
    if (mode === 'playing') hint.animate([{ opacity: 0, transform: 'translateY(4px)' },
      { opacity: 1, transform: 'translateY(0)' }], { duration: 160, easing: 'ease-out' });
  }
  hand.classList.remove('down');
  cue.textContent = text;
  if (target.parentElement === strip) ensureInView(target);
  hands.classList.toggle('inspecting', Boolean(inspect));
  hands.classList.toggle('marking', target.closest('.hud') !== null);
  hands.classList.toggle('keeping', target === slogan);
}

function moveHand(t: number) {
  if (step === 0) {
    hand.style.opacity = '0';
    return;
  }
  const shot = shots[step];
  const a = point(shots[step - 1].target, shots[step - 1].at);
  const b = point(shot.target, shot.at);
  // An asymmetric arc with a fast approach and a slower finish.
  const u = reduced.matches ? 1 : t * t * (3 - 2 * t);
  const bend = (step % 2 ? 1 : -1) * Math.sin(Math.PI * u) * 0.115;
  let x = a.x + (b.x - a.x) * u - (b.y - a.y) * bend;
  let y = a.y + (b.y - a.y) * u + (b.x - a.x) * bend;
  if (shot.inspect && applied && !reduced.matches) {
    // Step off the detail while it is inspected, then rejoin the spot before release.
    const [travel, settle, hold] = shot.ms;
    const rest = elapsed - travel - settle;
    const away = Math.max(0, Math.min(1, rest / 180, (hold - rest) / 160));
    const shift = glass.offsetWidth * 0.46 * Math.sin((away * Math.PI) / 2);
    x -= shift;
    y -= shift * 0.68;
  }
  hand.style.transform = `translate3d(${x}px,${y}px,0)`;
  hand.classList.toggle('above', y > stage.clientHeight - 68);
  hand.classList.toggle('flip', x > stage.clientWidth - 125);
  hand.style.opacity = String(step === 1 ? Math.min(1, t * 4) : step === shots.length - 1 ? 1 - u : 1);
}

function tick(now: number) {
  raf = 0;
  elapsed += Math.min(100, now - (lastTick || now));
  lastTick = now;
  const shot = shots[step];
  const [travel, settle, hold] = shot.ms;
  const t = travel ? Math.min(1, elapsed / travel) : 1;
  moveHand(t);
  if (shot.act && t === 1 && !applied) {
    shot.target.classList.add('aim');
    if (elapsed >= travel + settle) {
      applied = true;
      hand.classList.add('down');
      shot.act();
    }
  }
  if (elapsed >= travel + settle + hold) {
    shot.target.classList.remove('aim');
    // Carry fractional frames across shots so the eight-second loop does not drift.
    elapsed -= travel + settle + hold;
    applied = false;
    step = (step + 1) % shots.length;
    if (step === 0) {
      frames[0].rating = 0;
      frames[0].flag = frames[1].flag = '';
      draw();
    }
    beginStep();
  }
  raf = requestAnimationFrame(tick);
}

function sync() {
  cancelAnimationFrame(raf);
  raf = lastTick = 0;
  hands.hidden = pause.hidden = hint.hidden = mode === 'manual';
  demo.dataset.mode = mode;
  pause.title = mode === 'paused' ? '继续动画' : '暂停动画';
  pause.setAttribute('aria-label', pause.title);
  if (mode === 'playing' && ready && onscreen && !document.hidden) raf = requestAnimationFrame(tick);
}

pause.addEventListener('click', () => {
  if (mode === 'manual') return;
  mode = mode === 'playing' ? 'paused' : 'playing';
  sync();
});

function takeOver() {
  if (mode === 'manual') return;
  mode = 'manual';
  previous.getAnimations().forEach(animation => animation.cancel());
  demo.querySelector('.aim')?.classList.remove('aim');
  focusAt(null);
  sync();
}

function release() {
  if (!spaceHeld) return;
  spaceHeld = false;
  focusAt(null);
}

frames.forEach((f, i) => f.button.addEventListener('click', () => select(i)));
stars.forEach((star, i) => star.addEventListener('click', () => toggleRating(i + 1)));
pick.addEventListener('click', () => toggleFlag('pick'));
reject.addEventListener('click', () => toggleFlag('reject'));
slogan.addEventListener('click', () => toggleFlag('pick'));
prev.addEventListener('click', () => select(current - 1));
next.addEventListener('click', () => select(current + 1));
advance.addEventListener('click', () => setAdvance(!auto));

stage.addEventListener('pointerdown', takeOver, true);
stage.addEventListener('focusin', takeOver);
strip.addEventListener('wheel', takeOver, { passive: true });
// A pointer click hands the keyboard to the stage, so Tab toggles auto-advance there.
stage.addEventListener('click', (e) => {
  if (!e.detail) return;
  stage.focus({ preventScroll: true });
  keyboardMode = true;
});

let swipeStart: number | null = null;
let swiped = false;
const relative = (e: MouseEvent): Point => {
  const rect = photo.getBoundingClientRect();
  return { x: (e.clientX - rect.left) / rect.width, y: (e.clientY - rect.top) / rect.height };
};
photo.addEventListener('pointerdown', (e) => {
  swipeStart = e.clientX;
  swiped = false;
});
photo.addEventListener('pointercancel', () => {
  swipeStart = null;
});
photo.addEventListener('pointerup', (e) => {
  if (swipeStart !== null && e.pointerType === 'touch' && Math.abs(swipeStart - e.clientX) > 36) {
    swiped = true;
    select(current + Math.sign(swipeStart - e.clientX));
  }
  swipeStart = null;
});
photo.addEventListener('pointermove', (e) => {
  aim = relative(e);
  if (mode === 'manual' && zoom && e.pointerType === 'mouse') focusAt(aim);
});
photo.addEventListener('pointerleave', () => {
  aim = null;
});
photo.addEventListener('click', (e) => {
  if (e.detail && swiped) return;
  focusAt(zoom ? null : e.detail ? relative(e) : CENTER);
});

// Keys only count while focus is inside the stage. Tab stays native until a click or
// Enter hands the stage the keyboard; Shift+Tab or Escape gives it back.
stage.addEventListener('keydown', (e) => {
  if (e.metaKey || e.altKey || e.ctrlKey || e.isComposing) return;
  const key = e.key.toLowerCase();
  const onStage = e.target === stage;
  if (key === 'tab' && (!keyboardMode || e.shiftKey || !onStage)) {
    keyboardMode = false;
    return;
  }
  if (key === 'escape') {
    takeOver();
    focusAt(null);
    keyboardMode = false;
    if (e.target instanceof HTMLElement) e.target.blur();
    return;
  }
  if (key === 'enter' && onStage) {
    keyboardMode = true;
    return;
  }
  if (key === ' ' && !onStage) return;
  const commands: Record<string, () => void> = {
    arrowleft: () => select(current - 1),
    arrowright: () => select(current + 1),
    p: () => edit({ flag: 'pick' }),
    x: () => edit({ flag: 'reject' }),
    u: () => edit({ flag: '' }),
    tab: () => setAdvance(!auto),
    ' ': () => {
      spaceHeld = true;
      focusAt(aim ?? CENTER);
    },
  };
  const action = /^[0-5]$/.test(key) ? () => edit({ rating: Number(key) }) : commands[key];
  if (!action) return;
  e.preventDefault();
  takeOver();
  if (!e.repeat || key.startsWith('arrow')) action();
});
stage.addEventListener('keyup', (e) => {
  if (e.key === ' ') release();
});
stage.addEventListener('focusout', () => {
  keyboardMode = false;
  release();
});
window.addEventListener('blur', release);

new IntersectionObserver(
  ([entry]) => {
    onscreen = entry.intersectionRatio >= 0.25;
    sync();
  },
  { threshold: [0, 0.25] },
).observe(stage);
document.addEventListener('visibilitychange', sync);
reduced.addEventListener('change', () => {
  if (!reduced.matches) return;
  stopRatingPulse();
  takeOver();
});
new ResizeObserver(() => {
  positionLamp();
  ensureInView();
  if (zoom) focusAt(zoom);
  if (mode === 'paused') moveHand(Math.min(1, elapsed / (shots[step].ms[0] || 1)));
}).observe(photo);

mode = reduced.matches ? 'manual' : 'playing';
select(0);
positionLamp();
beginStep();
moveHand(0);
sync();
Promise.allSettled(
  frames.slice(0, 2).map((f) => {
    const img = new Image();
    img.src = f.src;
    return img.decode();
  }),
).then(() => {
  ready = true;
  sync();
});

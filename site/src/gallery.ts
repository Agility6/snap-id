// Positions are fractions of the uncropped image. The first frame is the loop's subject.
const sources = [
  ['1391', '夕阳下，树影与圆形路灯映在海湾前', .67],
  ['1362', '暖色天光下的海湾和礁石，近处有虚化的树枝', .55],
  ['1380', '沿海的摩天轮、楼群与外海小岛', .32],
  ['2123', '街口穿行的车流与远处的高楼', .61],
  ['2161', '橙色墙面前经过的行人', .63],
  ['2187', '黄色路面标线旁的让路标志和模糊的行人', .78],
  ['2207', '俯拍斑马线和等候过街的人', .64],
  ['2249', '夜里亮着橙色灯光的窗户与栏杆', .54],
  ['0853', '路灯在夜间的步道上投下光斑', .46],
] as const;

// The local comparison tool also imports this file directly from Node, without Vite.
export const asset = (path: string) => `${import.meta.env?.BASE_URL ?? '/'}${path}`;

export const gallery = sources.map(([id, alt, anchor]) => ({
  id, alt, anchor,
  file: `DSC_${id}${id === '2249' ? '_副本' : ''}.${id === '1391' ? 'JPG' : 'jpg'}`,
  src: asset(`photos/${id}.webp`), thumb: asset(`photos/${id}-sm.webp`),
}));

export const lamp = { x: .689, y: .409 };

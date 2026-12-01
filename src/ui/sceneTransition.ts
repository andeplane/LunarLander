// Fade up the incoming view while simulation and controls stay responsive.
export function revealScene(canvas: HTMLCanvasElement) {
  if (window.matchMedia('(prefers-reduced-motion: reduce)').matches) return;
  const id = 'scene-reveal';
  for (const animation of canvas.getAnimations()) {
    if (animation.id === id) animation.cancel();
  }
  canvas.animate([{ opacity: 0.12 }, { opacity: 1 }], {
    id,
    duration: 420,
    easing: 'ease-out',
  });
}

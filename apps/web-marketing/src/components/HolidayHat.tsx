'use client';

import { useEffect, useState } from 'react';

/**
 * The Santa hat on the header logo from 1 December to Twelfth Night (owner, 2026-12-08). It is
 * the app's own hat (paintSantaHat in packages/suskii_design), as public/brand/santa-hat.svg, and
 * it drops in once as the page opens. The season is the visitor's own calendar, read after the
 * page loads, so a page built in November still wears it in December and the server never
 * renders something the browser then contradicts.
 */
export function HolidayHat({ logoWidth, logoHeight }: { logoWidth: number; logoHeight: number }) {
  const [inSeason, setInSeason] = useState(false);
  useEffect(() => {
    const now = new Date();
    setInSeason(now.getMonth() === 11 || (now.getMonth() === 0 && now.getDate() <= 6));
  }, []);
  if (!inSeason) return null;
  const size = logoWidth * 0.6;
  return (
    <>
      <style>{`@keyframes suskii-hat-drop{0%{transform:translateY(-160%) rotate(2deg);opacity:0}18%{opacity:1}62%{transform:translateY(5%) rotate(19deg)}80%{transform:translateY(-4%) rotate(14deg)}100%{transform:translateY(0) rotate(16deg)}}@media (prefers-reduced-motion:reduce){.suskii-hat{animation:none!important}}`}</style>
      <img
        src="/brand/santa-hat.svg"
        alt=""
        aria-hidden
        className="suskii-hat pointer-events-none absolute max-w-none select-none"
        style={{
          width: size,
          height: size,
          // The middle of the brim sits 79% across the logo and 7.5% down, as in the app.
          left: logoWidth * 0.79 - size / 2,
          top: logoHeight * 0.075 - size * 0.84,
          transformOrigin: '50% 84%',
          transform: 'rotate(16deg)',
          animation: 'suskii-hat-drop 900ms cubic-bezier(0.22, 1, 0.36, 1) 300ms both',
        }}
      />
    </>
  );
}

# Web gaps Mac port: headless check screenshots (branch claude/project-thread-440gxg @ 8e27ca7)

All 1920x1200 offscreen, no audio.
- photo/, photo-hdr/ (--hdr), photo-half/ (--render-scale 0.5): qm_008 before photo mode, photo-saved (save=10), photo-ui (panel, ui=11), qm_011 inside photo mode, qm_014 after exit (view restored)
- rover/: --drive-at-rock, rover stopped at the boulder (t=20, 25)
- rover-dash/: --drive --camera cab@4, live LRV dash at t=8
- lander/: --hud-snapshot --autoplay, t=5 and t=20
- lander-missions/: --missions with no scores (cards sit in a ScrollView, which the offscreen ImageRenderer does not draw)
- lander-missions-demo/: --missions --demo-scores 0:900:3,1:700:2, picker with cards
- orbit/: --orbit --autoplay, t=5
- rover-dash-2/: after ee26c39 (three panel textures), --drive --autoplay --camera cab@4 at t=8 (270°, 0010 m) and t=12 (296°, 0025 m)
- parity-rows/: remaining web-parity rows on main 4294f44 (branch claude/project-thread-3gtqnn): menus and pause by keyboard, first Explore start near the ground, rover start places, HUD hidden behind start panels, pause on focus loss (Explore, rover, orbit, lander, campaign), cab panel backlight in shadow and sun with and without --hdr 4. Commands and logs in parity-rows/proof-log.txt

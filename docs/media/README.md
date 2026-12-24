# README demo

`bonsaipad-demo.gif` is the intentionally versioned, compact README illustration. Full recordings, model weights, generated evidence and build products remain excluded by the repository's `.gitignore`.

The GIF is derived from the existing `tic-tac-toe-social-30s.mp4` recording accompanying the **Offline Coding Agent on iPad** article in Kyle's iKyle.me website project. Its source is a 15-second selection from the 29.9-second social edit of the scroll-fixed physical M1 iPad recording, not a simulator or a staged animation. It shows code generation, Preview, JavaScript game tests, browser-log inspection and a final snapshot.

The selected source windows are 2–5 seconds (generation), 12–21 seconds (game tests), and 24–27 seconds (snapshot inspection). The original recording's elapsed-time counter and speed labels are preserved; its counter jumps at the two cuts. Generation/waiting portions are already accelerated in the source social edit; the game play-through remains at normal speed. Within each selected window, GIF conversion changes resolution, frame rate and palette only. It has no audio.

Re-export from that existing source recording with FFmpeg:

```sh
ffmpeg -i tic-tac-toe-social-30s.mp4 \
  -filter_complex '[0:v]split=3[code][play][snapshot];[code]trim=start=2:end=5,setpts=PTS-STARTPTS[codeclip];[play]trim=start=12:end=21,setpts=PTS-STARTPTS[playclip];[snapshot]trim=start=24:end=27,setpts=PTS-STARTPTS[snapshotclip];[codeclip][playclip][snapshotclip]concat=n=3:v=1:a=0,fps=8,scale=880:-1:flags=lanczos,split[frames][colors];[colors]palettegen=max_colors=96:stats_mode=diff[palette];[frames][palette]paletteuse=dither=none:diff_mode=rectangle[out]' \
  -map '[out]' -loop 0 -an docs/media/bonsaipad-demo.gif
```

The output is 880 × 660, loops continuously, and lasts 15 seconds. Keep future README media small and selected deliberately; put development screenshots and recordings under ignored `Evidence/`.

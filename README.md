# Headphone EQ

A parametric EQ for your headphones, in the [Omarchy](https://omarchy.org) bar. Pick your
model to start from its [AutoEQ](https://autoeq.app) preset, then compare and adjust it
while your music plays.

![Searching AutoEQ for the HD 650, and comparing two of its presets](preview.png)

## Features

- **AutoEQ built in:** search over 6,000 headphones and add a preset in one click.
- **Fair comparisons:** presets for the same headphones are matched in loudness, so the
  louder one doesn't win just for being louder.
- **Blind tests:** compare two presets as A and B without knowing which is which, then see which
  one you really prefer, and whether it could be luck.
- **No gaps:** switch presets in the middle of a song, and flip between the last two with `P`.
- **Presets for each pair:** keep a separate set for every pair of headphones you own.
- **Full editor:** drag points on the graph or type exact values. Up to 16 peak, shelf, cut
  and notch filters.
- **Hi-res friendly:** the EQ runs at your music's sample rate, in 32-bit float.
- **Feels like Omarchy:** follows your theme and works from the keyboard.

<p>
<img src="assets/blind.png" width="49%" alt="A blind test, asking whether A or B sounds better">
<img src="assets/editor.png" width="49%" alt="Editing a preset by dragging a point on its curve">
</p>

## Install

```bash
omarchy plugin add https://github.com/stephen101/omarchy-headphone-eq.git --enable
```

It needs PipeWire, WirePlumber, Python 3 and `wl-clipboard`.

## Use

1. Click the headphones icon in the bar, then **+**, and type the name of your headphones.
2. Pick them from the list. You get an AutoEQ preset, and a **Flat** one to compare it with.
3. Turn the EQ on with the switch at the top.
4. Press `P` to flip between the two.

Not sure which preset you prefer? Press **Blind test** and choose two of them. A and B
are shuffled every round, and you can close the panel halfway to change the song.

**Import** shows other AutoEQ presets for the same headphones, or takes a ParametricEQ file
you've copied. The other shortcuts are listed at the bottom of the panel.

To open the panel from the keyboard, add this to `~/.config/hypr/bindings.lua`:

```lua
o.bind("SUPER + ALT + E", "Headphone EQ", { panel = "stephen101.eq" })
```

## Tuning by ear

AutoEQ presets are a starting point. They're based on measurements from a test rig, not your
head, and fit and ear shape change what you hear, especially in the treble. If something
sounds off, duplicate the preset and adjust it.

## Good to know

- The EQ applies to whatever you're listening on, speakers included. Press `O` in the panel
  to turn it off.
- Sound stops for a moment the first time you turn the EQ on, and the first time you add a
  cut or notch filter.
- If you use another EQ as well, turn one of them off, or both will apply.
- Your searches stay on your computer. Only AutoEQ's list and the presets you pick are
  downloaded, from GitHub.

### Hi-res playback

By default, PipeWire converts everything to 48 kHz, with or without an EQ. To let it follow
your music, save this as `~/.config/pipewire/pipewire.conf.d/10-rates.conf` and log in again:

```
context.properties = {
    default.clock.allowed-rates = [ 44100 48000 88200 96000 176400 192000 ]
}
```

## Remove

Disable it first, so it can take its audio filter with it:

```bash
omarchy plugin disable stephen101.eq
omarchy plugin remove stephen101.eq
```

Your presets stay in `~/.config/omarchy/eq-presets`.

## Credits and license

Headphone presets come from [AutoEQ](https://github.com/jaakkopasanen/AutoEq) by Jaakko
Pasanen and the people whose measurements it uses. The audio engine started as the Parametric
EQ plugin by Prudhvi Yalamanchili, used under the [MIT license](backend/LICENSE).

Headphone EQ is [MIT licensed](LICENSE).

# Animate.css Extension for Quarto

`animate` is an extension for Quarto that provides a shortcode to play any [Animate.css](https://animate.style/) effect on a run of text.

Animations are only available for HTML-based documents.
Other formats, such as PDF and Word, print the text without the animation.

## Installation

```sh
quarto add mcanouil/quarto-animate@1.10.0
```

This will install the extension under the `_extensions` subdirectory.

If you're using version control, you will want to check in this directory.

## Turning it off

Set `enabled: false` under `extensions.animate` to switch the extension off.
Do this in the front matter of one page, or in `_quarto.yml` for a whole project.

```yaml
extensions:
  animate:
    enabled: false
```

A page with the switch off renders the text without the animation.
The default is `true`.

## Documentation

The full documentation lives at <https://m.canouil.dev/quarto-animate/>: every option, the validation rules, and all ninety-seven effects rendered.

[`example.qmd`](example.qmd) is a short, standalone starting point you can copy.

## Licence

[MIT](https://github.com/mcanouil/quarto-animate?tab=MIT-1-ov-file#readme).

[Animate.css](https://animate.style/) by Daniel Eden under Hippocratic License 3.0.

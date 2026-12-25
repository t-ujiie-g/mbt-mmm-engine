# Documentation

`mbt-mmm`, the npm package. The [README of the package](../npm/README.md) goes from a CSV file or JSON rows to the ROI of each channel; these pages take it from there.

1. [Preparing the data](data.md): files, JSON rows, roles, channels, regions, what a refusal means
2. [Models and priors](model.md): settings, priors, a run, comparing models, groups of channels
3. [Results and reliability labels](results.md): what the numbers are, every flag and what to do about it, a JSON report
4. [Planning](planning.md): budgets, forecasts, the next experiment, the evaluation of an event
5. [API](api.md): every function, class and constant

The code of each page is one TypeScript file; the checks of this repository run it as it stands. The MoonBit module is on [the front page](../README.md).

How the engine works and why is written for its developers: [the model](dev/MODEL.md), [the formats](dev/FORMATS.md), [the architecture](dev/ARCHITECTURE.md).

# Formats

The files mbt-mmm reads, what it keeps on the device, the file a client hands to an agency, and the messages between the page and the worker. Code cites the section names here; change this file in the same PR as the layout.

## Input files

CSV first; Excel (`.xlsx`) is later work (VISION §5). Reading never leaves the device. `bench/reference/table_reference.py` is the exact algorithm of everything below but the encoding, and `bench/golden/text.json` holds its cases.

- **Encoding**, decided on the host with `TextDecoder`: a byte-order mark wins; otherwise UTF-8 in fatal mode; if that fails, Shift_JIS (exports of Japanese ad platforms). The user can override it, and an application keeps the choice with the project.
- **Limits**: every dropped file is untrusted (AGENTS.md §8.2). `MAX_FILE_BYTES` = 50 MiB (50 × 1024 × 1024), `MAX_ROWS` = 1,000,000 rows with the header, `MAX_COLUMNS` = 500 cells in a row, `MAX_FIELD_LENGTH` = 10,000 characters in a cell (UTF-16 code units in the engine; the reference counts code points, which differ only outside the Basic Multilingual Plane), `MAX_CELLS` = 10,000,000 cells, the rows read times the cells of the header (short rows are filled with blank cells, so without it a 2 MB file of short rows under a header of 500 columns would ask for 500 million cells). The host compares the file's size in bytes before it decodes anything; the reader compares the length of the text with `MAX_FILE_BYTES` again (in characters, never more than its bytes: UTF-16 code units in the engine, code points in the reference), then while reading the rows, the cells of a row, the length of a field and the cells of the rows so far, each before anything grows past its limit. A file over a limit is refused with a message that names the limit; it is never cut short. The field limit also stops a quote that is never closed from swallowing the rest of the file: the error comes when the field passes the limit, not at the end of the text.
- **Lines**: a line ends with CR LF, LF or a lone CR. A byte-order mark at the very start is dropped. The last line needs no line end, and a line end at the end of the text adds no row. A line without any character is skipped, and the number skipped is reported; a line of blanks is a row.
- **Delimiter**: comma, tab or semicolon, decided from the first 10 lines that are not empty (`DELIMITER_LINES`), or given by the user. For this, every `"` switches between inside and outside quotes, and a line ends at a line end outside quotes. For each candidate its occurrences outside quotes are counted in each of those lines; a candidate qualifies when the count is the same in every line and above 0; the largest count wins, a tie going to the comma, then the tab, then the semicolon; when none qualifies the delimiter is the comma.
- **Quoted fields** per RFC 4180: a field that starts with `"` runs to the closing `"`, `""` inside it is one quote, and delimiters and line ends inside it are kept. After the closing quote only a delimiter, a line end or the end of the text may follow. A `"` elsewhere in a field is an ordinary character. Cells are not trimmed by the reader; numbers and dates trim their own.
- **Rows**: the first row is the header. A row with fewer cells than the header is filled with blank cells, and the number of such rows is reported. A row with more cells than the header is an error, unless every cell beyond the header is empty (a delimiter at the end of the line, as spreadsheets write it): those cells are dropped and the number of such rows is reported. A text without a row after the header is an error.
- **Errors** refuse the file whole. Each has a kind and, unless it is about the whole text, the line (counted from 1, as an editor shows it: empty lines and line ends inside quotes count) on which the row concerned starts: `too_large`, `too_many_rows`, `too_many_columns`, `field_too_long`, `unclosed_quote` (the text ends inside a quoted field), `after_quote` (something else than a delimiter or a line end after a closing quote), `extra_cells` (a cell that is not empty beyond the header), `too_many_cells`, `no_rows`.
- **Characters**: before a cell is read as a number or a date, ASCII spaces, tabs and ideographic spaces (U+3000) are dropped at its ends, and the full-width digits and `＋ － ． ， ％ ／`, with the minus sign U+2212, become their ASCII characters.
- **Numbers**, in this order: a sign and a currency sign (`¥ ￥ $ € £`), each at most once and in either order, with blanks allowed after the currency sign (`¥ 100`); digits, alone or with thousands separators (a first group of one to three digits, then groups of exactly three after a `,`); `.` and digits, with at least one digit before or after the point; an exponent (`e` or `E`, an optional sign, digits); a trailing `%`, or a trailing `円` when there is no currency sign in front (`1,500円`). A `%` changes nothing: `12.5%` is read as 12.5, the number as written. Anything else in a numeric column is a reported row, not a silent zero: blanks inside, a second sign, parentheses for a negative, `NaN`, `inf`, a unit after the number. So is a number too large for a double, or one above 0 and below 2.2250738585072014e-308, the smallest normal double, however many digits it has: the digits of a written exponent are read up to `EXPONENT_CAP` = 2 × `MAX_FIELD_LENGTH`, more than the digits of a cell can move the exponent back. A number whose digits make an integer below 2^53, with a decimal exponent within ±22 (as is any figure of at most 15 digits with at most 22 decimal places), is read as the nearest double; beyond that the first 18 significant digits are used and the result can differ from the nearest double by a few units in the last place. A written zero keeps its sign: `-0` is -0.0.
- **Typed columns**: a column is read whole, as dates or as numbers, each data row's cell as above (`read_date_column`, `read_number_column`). In a date column a blank cell is an error; in a numeric column it is kept as blank, for its role to decide (below). Every cell that cannot be read is reported with its row (the header is row 0, the first data row 1), never turned into 0, and the column is refused while any is; the engine's `DateColumn` holds a placeholder in such a row (a day, 0), which is never read since the column is refused. The report lists the first 20 such rows (`MAX_REPORTED_ROWS`) and counts all of them, so that a column of a million bad cells does not make a million-line message. Days and months are returned as read; a column that mixes them is refused when its granularity is decided ("Data preparation").
- **Blank cells** are read by the role of their column, as a missing date is ("Data preparation"): in a `kpi` column the date is missing, an input error that names the dates; in a `spend` or `media` column it is zero activity; in a `reach` and its `frequency` it is zero where both are blank, and reported with its dates where only one is; in a `control` column it is reported.
- **Dates**: a day as `2026-01-05`, `2026/1/5`, `20260105` or `2026年1月5日`; a month as `2026-01`, `2026/1` or `2026年1月`. The year has four digits and lies within 1900..2200 (`MIN_YEAR`, `MAX_YEAR`); month and day have one or two digits, two in the eight bare digits; `-` and `/` are not mixed. A day may be followed by midnight, as spreadsheets write a day: a blank or `T`, then `0:00` or `00:00`, optionally `:00` (`2026/1/5 0:00`, `2026-01-05 00:00:00`). A date that does not exist (2026-02-30), any other time of day (hourly rows are not days), six bare digits and a blank cell are errors. A date is held as its number of days from 1970-01-01 in the proleptic Gregorian calendar, a month as that of its first day; the days of the week are numbered from Monday, 0. A column is one granularity: day, week (the date is the week's first day) or month.

## Column roles

The user gives each column of each file one role; the tool proposes them from the header and the values.

| Role | Meaning |
| --- | --- |
| `date` | one per file, required |
| `kpi` | the outcome, exactly one in the project. It can be marked as **a count the channels report** (the conversions of the advertising platforms added up, not the business's own sales) |
| `spend` | a channel's spend |
| `media` | another measure of a channel's activity: impressions, clicks, GRP, posts sent |
| `reach` | the number of people a channel reached in the period |
| `frequency` | the average number of times each of them was reached |
| `split` | a column whose values name channels (媒体, キャンペーン): the `spend` and `media` columns of the file are summed per value, one channel each |
| `control` | something that moves the KPI and is not media (price, promotion, holiday flag, the volume of search queries). It is summed or averaged into periods, chosen with the role, and can be marked as **the volume of search queries** |
| `ignore` | everything else, the default for unrecognised columns |

**A control that is the KPI again.** Once the table is prepared, a `control` column whose series is mostly the KPI again (MODEL.md "Reliability labels", `kpi_like_control`: correlation with the KPI at least `KPI_LIKE_CORRELATION`, read by `controlCorrelations`) is set to `ignore`, with a mark that keeps its correlation and says why; the user can put it back, which the mark records, and it is then left as it is. A file of sales often holds units sold or orders beside them, and as a control such a column takes the advertising's effect into itself. The diagnosis before any run names a control that is still KPI-like, and every label of a run with it is low.

Ad platform exports are usually long (one row per day and campaign), sales data wide (one row per day). `split` turns the first into the second. The mapping, with the values each channel was built from, is kept by an application with the project so a new export of the same shape maps itself.

**Grouping.** The values of a `split` column are often campaigns, several of which make one channel (the search campaigns of an account, its display campaigns). The project keeps, per file, pairs of a value and the channel it is put in; the values are replaced by their channels before the rows are summed (`group_keys`, then `split_sum`, in the reference), so the rows of every campaign of a channel add up. A value no pair names is a channel of its own; when a value is named twice the first pair counts; a blank channel name is refused. To list the values for grouping, the engine gives each with the total of a numeric column over its rows (`split_values`), for up to `MAX_SPLIT_VALUES` (1,000) distinct values. The number of channels a `split` column may create, after grouping, is capped (`MAX_SPLIT_CHANNELS`, 50): a column with more is refused as a `split` with a message, not turned into thousands of channels. The channels come in the order their values first appear in the file; rows of the same date and value are summed, and a blank value is refused (`split_sum` in the reference). The names of channels, like column headers and file names, are data from the file: they are kept as values (in arrays or a `Map`), never as the keys of a plain object (`__proto__`), and are shown as text, never as HTML.

### Channels

A channel is a name and the columns given to it: `spend` columns, and either `media` columns or one `reach` with its `frequency`. Columns of different files can belong to one channel (spend from the accounts, impressions from the platform). Several `spend` columns, or several `media` columns, are summed: the exports of one medium by year, or by account. The days that two or more of them cover are counted and reported (`overlap_days`): summing is right for two accounts and wrong for one export dropped twice, and only the user can tell which. A reach and a frequency do not sum, so a channel has one of each at most. What the columns are decides how the channel is modelled (MODEL.md "Channels"):

| Columns of the channel | Variable | Effect |
| --- | --- | --- |
| `spend` | `media`, the spend itself | `roi` |
| `spend` and `media` | `media`, the other measure; the spend is only the total | `roi` |
| `spend`, `reach` and `frequency` | `reach_frequency` | `roi` |
| `media` alone, or `reach` and `frequency` alone | as above | `share`: a channel without spend has no ROI |

- A `media` column can be marked as an **outcome the channel reports** (visits to a product page, conversions the platform counts). It is modelled the same way, flagged in the result, and the flag lowers the channel's label (MODEL.md "Channels").
- A `reach` without a `frequency`, or the reverse, is not a channel: an application asks for the other, or for the column to be given the role `media`.
- The KPI is in currency or is a count; for a count the project holds the value of one unit in currency, or says there is none (MODEL.md "Channels", "A count without a value per unit").
- The project also holds, per channel, its kind (television, search, ...) and the priors as they were entered (MODEL.md "Priors as they are asked"), so an application can show them again as the user gave them. The kind chooses the explanations shown beside the priors and changes no prior. It does two more things (MODEL.md "Reliability labels"): a channel of the kind `search` in a project with no control marked as the volume of search queries gets the flag `no_search_volume`, because demand moves both the spend on search and the KPI; and a channel of a kind that harvests demand already there (`DEMAND_KINDS`: `brand_search`, searches for the brand's own name, and `retargeting`, people who already visited) gets `demand_harvesting`. The kinds are `other` (the default), `television`, `search`, `brand_search`, `social`, `video`, `display`, `retargeting`, `audio`, `outdoor`, `print`, `affiliate` and `shopping`; the engine reads only `search` and `DEMAND_KINDS`, and any other string is a kind without flags.
- The project also holds, per channel, its **group**: what the channel does (awareness, consideration, harvesting), the upper of the two tiers of MODEL.md "Layers", by a name the user chooses, or none. The group changes neither the table nor the model of the channels; a layered run (`mediaModel`, `groupModel`) takes it as `Grouping`. An application may propose a channel's kind from the words of its name and the group from the kind, from a table of its own that the user can replace (VISION §4-7), and keep what the user chose for the next project.
- **Declared periods** (a sale, an event, a closure): a name and one or more ranges of dates, first and last day included. Each name becomes one control whose value in a period is the share of the period's days the ranges cover (3 days of a week are 3/7); ranges that overlap or touch are merged first.

## Data preparation

From several sources to one table, one row per period (`prepare` in `bench/reference/prepare_reference.py`; `bench/golden/prepare.json`). A source is one numeric column with the dates of its file, after a `split` one series per value. Dates are day numbers, the days since 1970-01-01.

1. **Granularity of a source** (`detect_granularity`): months if every date is a month; weeks if there are at least two dates and every step between them is a multiple of 7 days; days otherwise. The user can override it. A column that mixes months and days is refused.
2. **The model's period** is the coarsest among the sources, and without `daily` never finer than a week: all daily gives weeks (the default), any weekly source gives weeks, any monthly source gives months. Weeks start on Monday. `periods_per_year` is 365.25 / 7 for weeks (`WEEKS_PER_YEAR`) and 12 for months (`MONTHS_PER_YEAR`). A spec with `daily` asks for a model of days, for the evaluation of an event: every source must then be daily (`not_daily` otherwise, naming the first that is not), every day is a period and `periods_per_year` is 365.25 (`DAYS_PER_YEAR`). The package's `modelOf` gives the model of such a table the day of the week of its first day (`firstWeekday`), which becomes `first_weekday` when the model's config does not set it (MODEL.md "Baseline").
3. **The periods kept** are those that lie wholly within the dates every source covers (from the first day of its first row to the last day of its last row). The sources summed for one channel and role cover together the days from the first of them to the last; a day between them that none covers is zero activity. The days of each source that fall outside them are counted and reported (`dropped_days`). Fewer than 8 periods (`MIN_PERIODS`) is an input error.
4. **Into periods** (`to_periods`): a source whose rows are the model's periods already (a week starting on Monday for a weekly model, a month for a monthly one) is used untouched. Any other source is put on days first: daily values as they are, a weekly value spread evenly over its 7 days, a monthly value over the days of its month. Days are then summed into periods, from the first day to the last. Spreading is an approximation; the sources it was applied to are listed with the prepared data (`spread`). A day a source does not cover counts 0, which only happens to one of the sources summed for a channel.
5. `kpi`, `spend` and `media` are sums. A `control` is a sum or a mean, chosen with its role; for a mean, every day of a coarser row gets the row's value and the days of a period are averaged.
6. `reach` and `frequency` are not summed: the people reached on two days are partly the same people, so the reach of a week is not the sum of its days. A source with these roles has the model's period already. A finer one is an input error (`reach_finer_than_period`) that offers the way out: give the impressions (reach times frequency, which do sum) the role `media` instead. Weeks that do not start on Monday are refused too (`reach_off_period`). The frequency is above 0 exactly where the reach is; anything else is reported with its dates (`reach_without_frequency`).
7. **Blanks and missing dates.** In a `spend`, `media`, `reach` or `frequency` source a blank cell or a date missing inside the source is zero activity. In the `kpi` source and in a `control` it is an input error that names the dates (`missing_kpi`, `missing_control`): sales and controls are never guessed. Two rows for one period of a source, or rows whose periods overlap (after a `split`, per value), are refused (`duplicate_date`, naming the later row of each), and so is a negative `spend`, `media`, `reach` or `frequency` (`negative`).
8. **Channels** are assembled as "Channels" above says. A channel whose variable is zero in every kept period is left out of the model and reported (`left_out`); it is not an error. A channel with a `spend` source that is zero in every kept period while its variable is not is an input error (`spend_all_zero`): an application asks for the spend column to be removed, which makes the channel one without spend.
9. **Periods with a variable but no spend.** For a channel with both, the periods in which the variable is above 0 and the spend is 0 are reported (`delivery_without_spend`), and so is the reverse (`spend_without_delivery`). The data is used as it is: free delivery exists, and so do invoices booked in another month. An application should say that spend left out by mistake makes the ROI too high.
10. **Flags from the inputs**: `reported_outcome` for a channel whose variable is marked as an outcome it reports, `no_search_volume` and `demand_harvesting` as above, and `reported_kpi` for every channel when the KPI is marked as a count the channels report. They travel with the channel into the model (`mmm_push_channel`) and into its label.

A run of consecutive periods in which the KPI is 0 may be a gap in the records rather than sales. Zero and "no record" cannot be told apart from the file, so the engine keeps the run as it is; an application can point it out and offer it as a declared period, which makes it a control. Nothing is refused or labelled for it.

The refusals are `PrepareError` with one of the kinds above, or `no_kpi` (not exactly one `kpi` source), `unknown_source`, `bad_channel` (a reach without its frequency, a reach beside another variable, a channel of no column, a column named for a role it does not have, such as a spend given as the channel's `media`, or one column given twice to be summed), `too_few_periods`, `bad_interval` (a range that ends before it starts, or that reaches outside 1900-01-01 to 2200-12-31, `FIRST_DAY` to `LAST_DAY`), `blank_split_value`, `too_many_split_values`, `mixed_dates`, `bad_source` (a source of no rows, with days and values of different lengths, with a day outside `FIRST_DAY` to `LAST_DAY`, or a `control` that names a column of another role; also the lists of a `split` of different lengths), `not_daily` (above) and `too_large` (a value, or a sum of values in a period, past the largest double: `1.7e308` is a number, but two of them in a week are not; a sum of a channel's columns names the channel). A source made from the columns of a file never meets the shape checks of `bad_source`; one rebuilt from a stored project can. Each refusal carries the source or channel and the days to show: the first 20 (`MAX_REPORTED_ROWS`) and the number of all of them, as for the bad cells of a column.

## Geography

The input of a geo model (MODEL.md "Geography"). It is in the reference (`prepare_geo`, `read_geos`, `split_geos` in `bench/reference/prepare_reference.py`; `bench/golden/prepare_geo.json`), in the engine's `table` and in its exports (`mmm_read_geos`, `mmm_split_geos`, `mmm_prepare_geo`, "Engine exports"), read through the glue (`readGeos`, `splitGeos`, `prepareGeo`, whose table `buildGeo` takes), and in the package: `Engine.readGeos`, `splitGeos` and `prepareGeo`, whose table `modelOf` makes the model of ("Worker messages"). A project without a geo column is prepared as "Data preparation" says, by the same code.

- **The `geo` role.** One optional column per file whose values name geographic areas (都道府県, a broadcast area, a sales region). A file with one is long: one row per date and geo, and its other columns are read per geo, as a `split` column's values give one series each. A file may have both a `split` and a `geo` column; then a series is a pair of a value and a geo. Rows of one date, geo (and value) are summed, as `split` sums them; a blank cell among them makes the date blank in the KPI and in a control (it is then refused, "Data preparation" 7) and adds nothing to an activity. The rows of a mean-control, a reach or a frequency do not sum: two of one date and geo are refused (`duplicate_date`). A column's name is that of one source: two of the same name are refused (`bad_source`), and so is a control given both as a sum and as a mean.
- **The geos of the project** are those of the `kpi` source, in the order they first appear in it; a model of two or more geos is a geo model. A geo that another source names and the KPI does not is refused (`unknown_geo`), and so is a blank geo (`blank_geo`). A geo the KPI has and another source lacks is zero activity there for a channel's column, as a `split` value without a row on a date is, and refused in a control (`missing_control`). A KPI of one geo, after the mapping below, gives the national table of that geo. Every geo must cover the same periods: the kept periods ("Data preparation" 3) are computed per geo, and geos whose kept periods differ are refused (`geo_periods_differ`, naming the periods some geos keep and others do not, and the geos that lack one of them), as Meridian refuses them. The KPI and a control cover, in each geo, the dates of that geo's rows; a channel's column covers in every geo the dates of its whole file, as each series of a `split` does (platform exports leave out the rows without activity). Nothing is filled in or dropped silently.
- **Population.** A table of two columns, geo and population, one row per geo of the project, is required with two or more geos. A population that is blank, not a number, not finite or not above 0 is refused (`bad_population`; Meridian only warns), and so is a geo of the KPI without one (`missing_population`) or a geo named twice (`bad_population`). A row for a geo the project does not have is ignored, whatever its population, and reported (`ignored_population`). Official tables of population (Japan's prefectures, say) belong to the application, not to the package.
- **Files without a `geo` column** in a geo model:
  - the KPI: refused (`kpi_without_geo`); sales are never allocated;
  - a channel's columns: the channel is **national**. Its series is allocated to the geos by population in the model (MODEL.md "Geography", "Scaling": it is never expanded into geo series), and it takes the flag `national_only`. The prepared table names those channels (`national_only`, their positions) and the glue puts the flag among the channel's; whether a label reads it is open (MODEL.md "Reliability labels of a geo model"), and until then the model's exports do not take it. The package types it as what a geo table and a geo model may say of a channel (`GeoInputFlag`), outside the flags of a label (`Flag`, `InputFlag`): should a label come to read it, it joins those and the tables stay as they are. A channel's columns are all per geo or all national; a mix is refused (`mixed_geo_channel`);
  - a control: the same series in every geo (a national price, a holiday).
- **Aggregating geos.** An optional mapping of pairs of a geo and the geo it is put in (prefectures to broadcast areas, say) is applied before the rows are summed, as the grouping of a `split` is ("Grouping"): a geo no pair names stays as it is, the first pair of a geo counts, a blank target is refused (`blank_geo`). Populations are summed by the same mapping. What cannot be summed is handled as "To the country" does: a mean-control of several geos put in one is averaged with their populations as weights (a geo's own row of the table, else the sum of the rows put in it), and a reach or a frequency of several is refused (`reach_over_geos`). In the KPI and in a control, a date on which one of the geos put together has no row is refused as missing (`missing_kpi`, `missing_control`), naming the geos: their sum would be short without a word. The package holds the generic mapping only; the tables of Japan's areas belong to the application. The default unit an application proposes is the broadcast area (decided 2026-12-19: the engine takes any geos, and television varies by broadcast area only).
- **Limit.** At most `MAX_GEOS` geos after the mapping, **provisionally 50**: it holds Japan's 47 prefectures, and a model of 50 geos and 10 channels already has about 800 parameters and 8,000 draws of them take about 50 MB (MODEL.md "Geography"); more would be refused (`too_many_geos`) rather than run out of memory in a browser. The engine's `build_geo_model` refuses more itself (`GeoCount`; `MAX_GEOS` in `model`). To be confirmed after the measurements of step 2-5. The distinct values of a `geo` column are counted before anything is allocated per geo, as `MAX_SPLIT_VALUES` counts a `split`'s: a column may name up to `MAX_SPLIT_VALUES` (1,000) geos before the mapping, and a KPI of more than `MAX_GEOS` after it is refused. The constant is `model`'s alone; `table`, which does not import it, is given the limit by the entry (`prepare_geo`'s `max_geos`), and the package has it as `LIMITS.maxGeos` ("Engine exports", `mmm_limits`).
- **Geo names** are data from the file, like channel names: kept as values (arrays or a `Map`), never as the keys of a plain object, shown as text, never as HTML, and prefixed when written to a spreadsheet ("Tables written for a spreadsheet").
- **To the country.** A file of geos can be summed to one national series per column (KPI, spend, media and sum-controls summed over geos in each period; a mean-control averaged with the populations as weights; a reach or frequency cannot be summed and is refused, as in "Data preparation" 6). The refusal of a reach or frequency is `reach_over_geos`. The flag `country` of the project asks for it, and the result is the national table of "Data preparation", its rows summed per date before anything else; a KPI, or a channel's other columns, may then be national already, `MAX_GEOS` does not apply, and the populations are read only for a mean-control of several geos. A date on which a geo has no row in the KPI or in a control is refused, as in the mapping above. This is what the evaluation of an event reads (MODEL.md "Geography", "Results of a geo model"), and it gives the national model of the same data for comparison.
- **The prepared table** of a geo model holds the geos in order, their populations and, per source, a `G x T` series in layout order or a `T` series for a national one; what "Data preparation" 8 to 10 says of a channel (left out, its refusals, its reports and its flags) is computed on its national series (the sum over geos), provisionally (MODEL.md "Reliability labels of a geo model"). Declared periods are national controls.
- **Refusals** are the kinds of "Data preparation" and those named here: `blank_geo`, `too_many_geos`, `kpi_without_geo`, `unknown_geo`, `mixed_geo_channel`, `bad_population`, `missing_population`, `geo_periods_differ` and `reach_over_geos`. Beside the source and the days, a refusal carries the geos to show, the first 20 (`MAX_REPORTED_ROWS`): as the file names them, or for what is found after the mapping, those of the project.

## On-device storage

The package stores nothing and reads nothing from storage. An application keeps its projects (the dropped files, the prepared table, the runs, its templates) where it chooses, the origin private file system for instance, and reads them back as untrusted (AGENTS.md §8.2). A run kept with its model and its `Run` (chains and results) needs nothing else for the plans ("Worker messages").

## Result file

The file a client exports and sends to its agency, made by `Engine.resultFile` from a run, and read back with `readResultFile`. A run of a geo model gives the same file, with its national results only (MODEL.md "Results of a geo model"): no name, population, series or number of a geo, and nothing that says the model had geos. The tests hold it equal, field by field, to the file of the same results over the country's series. UTF-8 JSON, indented, readable in a text editor: `resultFileText` gives the text, which an application can show exactly before it is saved. Numbers that are not finite are written as null.

```
{ "format": "mbt-mmm-result", "version": 1, "level": "index" | "amounts", "engine",
  "periods":  { "granularity", "first", "last" (start dates, YYYY-MM-DD, null without the table), "count" },
  "settings": { "sampler": { seed, chains, warmup, draws, targetAccept, multipliers }, "config" },
  "run":      { data_level, points_per_effect, divergent, draws, flags },
  "multipliers",
  "channels": [ { name, variable, effect, roi_index, media_share, response_curve, reliability } ],
  "amounts":  null | { kpi_value, baseline_share,
                       channels: [ { name, spend, contribution, roi, marginal_roi, priors } ] } }
```

Two levels, chosen by the client at export (decided 2026-12-07):

| Level | Contains | Does not contain |
| --- | --- | --- |
| `index` (default) | per channel: `roi_index`, its ROI over the spend-weighted mean of the channels' mean ROI (channels with spend), times 100; `media_share`, its contribution over the sum of the channels' mean contributions; `response_curve`, the curve at each multiplier over the channel's mean contribution (1 at the present spend); its label, flags and diagnostics. Per run: the periods covered, the sampler settings, the baseline configuration, the engine version, the run's level and warnings | the KPI series and totals, ROI and contributions in currency, the baseline share, the value of a unit of KPI, the priors (an ROI prior is in currency) |
| `amounts` | everything in `index`, plus per channel its spend, its contribution in currency (KPI units times `kpi_value`), ROI and marginal ROI with their intervals and the priors set for it, and the baseline share (the sum of the mean baseline over the sum of the mean baseline and the mean contributions) | the KPI series |

Each summary of `index` is a summary of the run divided by one positive constant of the same run, so its 5%, 50% and 95% points stay quantiles. Saturation and carry-over read-outs are not in the file; adding them needs the check below first.

Why `index` leaves out both the ROI in currency and the share of the KPI: the agency knows the spend, so ROI times spend is the contribution in currency, and that divided by the share is the client's total sales. The check, run by the tests: multiplying every amount of KPI in a run's results by any `k` leaves the `index` file unchanged, so nothing in it can be worked back to the scale of the KPI; the tests also list every field of `index`, so that a new one cannot be added without passing this check first.

An agency reads the file as it is, or its channels as CSV; nothing in a result file can rebuild the series it came from. `readResultFile` reads one back for a program. A file is read as untrusted: at most 16 MiB, UTF-8, `JSON.parse` with `__proto__` keys refused, every field checked (format, version, level, enumerations, lengths against `multipliers` and the channels, dates as days of the calendar with the first not after the last, channel names each once and the amounts' channels the same names in the same order, multipliers increasing), and refused whole on any failure; an `index` file that carries amounts is refused.

**Tables written for a spreadsheet** (`toCsv`, `channelTable`): comma-separated, CRLF line ends, a UTF-8 byte-order mark so that spreadsheets read it as UTF-8, a number that is not finite as an empty cell. Whatever the package writes as CSV carries names that came from a file: a text cell that starts with `=`, `+`, `-`, `@`, a tab or a carriage return is prefixed with `'`, so that a spreadsheet does not read it as a formula; a cell with a comma, a quote or a line break, or that starts or ends with white space (the characters JavaScript's `String.trim` removes), is quoted. `text.json` holds the cases (`csv_cells`, `csv_cell` in `table_reference.py`), and `toCsv` is tested against them.

## Engine exports

What `engine_worker` exports to the worker glue (`engine_worker/js/host.mjs`). The wasm imports nothing and exports its memory as `memory`. Every number crosses as an f64 in linear memory: the host asks `mmm_input(bytes)` for room and writes the input there, little-endian; an export that writes reads it from `mmm_output()` and returns how many f64s it wrote. Input is at most 256 MiB and output at most 512 MiB (`wasmio`). One instance holds one dataset, its model and one chain. A model of geos is sampled by the same chain exports; the exports after a run (from `mmm_pool_chain` on) take it too and write the results of the country (MODEL.md "Results of a geo model"), with `T` the periods and `C` the channels: a plan, a span or a set of periods is the country's, and the labels are read by the national rules, provisionally (MODEL.md "Reliability labels of a geo model"). `mmm_next_move` and `mmm_event_effect` take a national model only and answer `ERROR_INPUT` for a geo model.

Numbers alone cross as f64s. What holds text (the rows of a file, the sources and the prepared table, the detail of an error) crosses **packed**: little-endian, a `u8`, an `i32` or an `f64` as such, a flag as a `u8` 0 or 1, a string as its UTF-8 byte length (`i32`) then its bytes, an optional string as a flag then the string when the flag is 1, a list as its length (`i32`) then its items. Such an export returns the number of bytes. The engine checks every length against the bytes that follow before it makes anything of that size, and refuses input that is cut short, runs past its end or is not UTF-8 (`ERROR_INPUT`). A blank value in a list of `f64` is NaN.

A negative return is an error code. After `ERROR_CSV` and `ERROR_PREPARE`, `mmm_error_detail()` writes the packed detail and returns its number of bytes.

| Code | Name | Meaning |
| --- | --- | --- |
| -1 | `ERROR_INPUT` | the input is not what the export expects (no KPI or model yet, a series of another length, a value out of range) |
| -2 | `ERROR_DATA` | the data cannot be modelled (`DataError` of MODEL.md "Input errors") |
| -3 | `ERROR_CHANNEL` | the description of the channels does not fit the data (`ChannelError`) |
| -4 | `ERROR_SCALE` | the KPI is constant or a channel's variable is zero throughout |
| -5 | `ERROR_KNOTS` | a baseline larger than the data: more knots than periods, or more seasonal columns (`2 fourier_order`) than periods, or a first day of the week out of range |
| -6 | `ERROR_OUTPUT` | the output does not fit in memory |
| -7 | `ERROR_PLAN` | a plan the engine refuses: a reallocation's bounds, budget or steps, the plan of a forecast or of a next move (MODEL.md "Budget reallocation", "Forecast", "Next move") |
| -8 | `ERROR_CSV` | the CSV reader refused the file (`CsvError`, "Input files"); detail: the kind as a string, the line as an `i32` (-1 for the whole text) |
| -9 | `ERROR_PREPARE` | no table can be made from the sources (`PrepareError`, "Data preparation"); detail: the kind, the source as strings, the number of days to show as an `i32`, the first of them as a list of `i32`, then the first of the geos to show as a list of strings (empty but in a refusal of "Geography") |

| Export | Input | Returns, and the output |
| --- | --- | --- |
| `mmm_read_csv(delimiter)` | the UTF-8 text of a file (decoded on the host, "Input files") | 6: the delimiter's code point, the rows with the header, the cells of the header, the lines skipped, the rows padded, the rows trimmed; the rows are kept. `delimiter` is 0 to detect it, or 9, 44 or 59 |
| `mmm_csv_rows(first, count)` | | packed: the rows from `first` (the header is 0), at most `count`, each a list of strings |
| `mmm_read_numbers(column)` | | `n`, the `n` values of the data rows (NaN for a blank or a bad cell), the number of bad cells, the number reported and their rows |
| `mmm_read_dates(column)` | | `n`, the `n` kinds (0 a day, 1 a month), the `n` dates in days since 1970-01-01, the bad cells as for numbers, then the granularity: 0 days, 1 weeks, 2 months, -1 for a column with a bad cell or that mixes days and months |
| `mmm_split(column)` | packed: the `n` days of the data rows (list of `i32`), their `n` values (list of `f64`, NaN for a blank), then the groups (a count, then pairs of strings: a value of column `column` and its channel) | packed: the names of the channels (strings) in the order they appear in column `column` after grouping, the days in ascending order (list of `i32`), one list of `f64` per name |
| `mmm_split_values(column)` | packed: the `n` values of one numeric column of the data rows (list of `f64`, NaN for a blank) | packed: the distinct values of column `column` (strings) in the order they appear, then their totals (list of `f64`) |
| `mmm_prepare()` | packed sources (below) | packed prepared table (below) |
| `mmm_read_geos(column)` | | packed: the distinct geos of column `column` (strings) in the order they appear, then the index of each data row's geo among them (list of `i32`) |
| `mmm_split_geos(column, geo_column)` | as `mmm_split` | packed: the names of the channels (strings), the geos of column `geo_column` (strings), then per name its rows, one per day and geo in ascending order of the day then of the geo's index: days (list of `i32`), indices of their geos (list of `i32`), values (list of `f64`, NaN when all the cells summed are blank); a day of the file on which a name has no row is a blank row of its first geo |
| `mmm_prepare_geo()` | packed sources with their geos (below) | packed prepared table of a geo model, or a national one (below) |
| `mmm_drop_csv()` | | forgets the file |
| `mmm_default_config(n_times, periods_per_year)` | | 8: knots, Fourier order, period, `max_lag`, `season_sd`, `season_power`, `group_rho`, `first_weekday` (-1: no weekday columns) (MODEL.md "Defaults") |
| `mmm_recurring_peaks(periods_per_year)` | the KPI, one value a period | 2 a run: the first bin (`t mod floor(periods_per_year)`) and the number of bins of each period of the year in which the KPI rises every year (MODEL.md "Recurring peaks of the KPI"); none below two years |
| `mmm_control_correlations(n_times)` | the KPI, then each control, `n_times` each, as the model reads them | per control 2: its correlation with the KPI (NaN when either is constant) and 1 when it is mostly the KPI again (MODEL.md "Reliability labels", `kpi_like_controls`), else 0 |
| `mmm_calendar_share(periods_per_year)` | a series, one value a period (the KPI or a channel's variable) | 1: how much of it repeats with the calendar (MODEL.md "Reliability labels", `calendar_share`), as `seasonal_overlap` reads it; NaN below two years or for a constant series |
| `mmm_default_priors(reach_frequency)` | | 10: the default priors of a channel, in the order of the fields of `Priors` (`roi_mu`, `roi_sd`, `share_a`, `share_b`, `alpha_a`, `alpha_b`, `ec_mu`, `ec_sd`, `slope_mu`, `slope_sd`) |
| `mmm_prior_steps()` | | 8: the steps an application offers besides the defaults (MODEL.md "Priors as they are asked"): `alpha_a`, `alpha_b` gone quickly, then lasting several weeks; `ec_mu`, `ec_sd` saturating early, then late |
| `mmm_roi_prior_from_range(low, high)` | | 2: `roi_mu`, `roi_sd` of the LogNormal whose middle 90% is `low` to `high` |
| `mmm_roi_prior_from_estimate(estimate, standard_error)` | | 2: `roi_mu`, `roi_sd` of the LogNormal with that mean and standard deviation |
| `mmm_roi_prior_reading(roi_mu, roi_sd, value)` | | 3: the low and high ends of the prior's middle 90%, and its probability of an ROI above `value` |
| `mmm_paid_total_prior(kpi_total)` | the spend totals of the channels with spend | 2: `roi_mu`, `roi_sd` of their common ROI prior for a count KPI without a value per unit (MODEL.md "Channels") |
| `mmm_reset()` | | forgets the dataset, its model and every run |
| `mmm_set_kpi()` | the KPI, `T` | `T`; starts a new dataset |
| `mmm_push_control()` | a control, `T` | the number of controls |
| `mmm_push_channel(reach_frequency, share, flags)` | 10 priors, then spend, variable and frequency, `T` each (zeros where a channel has none) | the number of channels; `flags` is the flag word (below) of the channel's flags from the inputs, which its label then takes |
| `mmm_set_groups()` | the group of each channel pushed, a whole number from 0 below 2^31 - 1, or -1 for none; empty for none at all | the number given; `mmm_build` reads them (MODEL.md "Groups of media"), and a channel pushed later forgets them |
| `mmm_set_geo_kpi(n_geos)` | the KPI of each geo, `n_geos` rows of `T` geo by geo | `T`; starts a new dataset of geos (MODEL.md "Geography"), forgetting the national one. `ERROR_INPUT` for fewer than 2 geos (one geo is the national model: `mmm_set_kpi`), more than `MAX_GEOS` or an input that is not `n_geos` rows |
| `mmm_set_population()` | the population of each geo, `G` | `G` |
| `mmm_push_geo_control(national)` | a control, `T` read by every geo when `national` is 1, else `G` rows of `T` | the number of controls |
| `mmm_push_geo_channel(reach_frequency, share, flags, national)` | as `mmm_push_channel`, the spend, variable and frequency each `T` when `national` is 1, else `G` rows of `T` | the number of channels; `mmm_set_groups` reads the groups of these channels |
| `mmm_build(n_knots, fourier_order, period, max_lag, season_sd, season_power, group_rho, first_weekday, kpi_value)` | | the number of parameters `P`; builds the geo model of a dataset of geos (one `sigma`; its population is needed: `ERROR_INPUT` without it, `ERROR_DATA` for one not positive), else the national model; forgets the runs of the previous model. NaN for `season_sd`, `season_power` or `group_rho` is a config without that key: its default (MODEL.md "Defaults"). `first_weekday` from 0 to 6 adds the weekday columns, -1 none (MODEL.md "Baseline"). A model may have no channel pushed (MODEL.md "No channels") |
| `mmm_quick()` | | `P`: the quick estimate, unconstrained, of the national or geo model |
| `mmm_chain_start(seed_high, seed_low, chain, warmup, draws, target_accept)` | | 0; the chain, of the national or geo model, starts from the quick estimate with the seed `seed_high * 2^32 + seed_low` (each half read as unsigned) |
| `mmm_chain_advance(transitions)` | | the transitions that remain; the host calls it in small steps to report progress and to stop |
| `mmm_chain_divergent()`, `mmm_chain_step()` | | the divergent transitions after the warm-up; the step size |
| `mmm_chain_draws()` | | `draws * P`: the finished chain's draws, draw by draw |
| `mmm_pool_chain(divergent)` | one chain's draws as `mmm_chain_draws` wrote them | the number of chains pooled; every chain must have as many draws |
| `mmm_summarise()` | the multipliers of the response curves, `M` | the summary below; the calendar shares of its labels are taken over the model's seasonality period (`config.period`) |
| `mmm_layers()` | each channel's group, a whole number from -1 (none) below `C`; after `mmm_summarise`, before another chain is pooled | the layers below |
| `mmm_reallocate(budget, steps)` | nothing for the default bounds, or each channel's lower bound then each channel's upper bound, as multiples of its present spend scaled to the budget | the budget (`budget` NaN keeps the present total); the spend of each channel before, then after, then the steps it took; summaries of each channel's contribution before, then after, then of its ROI after; summaries of the total before, the total after and the uplift |
| `mmm_forecast(horizon, with_noise, noise_high, noise_low)` | per control 1 (planned) or 0 (at its mean) and `H` values; then each channel's planned variable, then each channel's planned frequency, `H` each | per control 1 if it was assumed at its mean; summaries of the baseline (`H`), the contributions (`C` × `H`), the expected KPI (`H`), each channel's total (`C`), the uplift, the expected total, then the predicted KPI (`H`) and its total, NaN unless `with_noise` is 1. `ERROR_PLAN` for a plan `forecast` refuses, a planned control with a series per geo included |
| `mmm_event_effect(horizon, segments, seed_high, seed_low)` | the plan as `mmm_forecast` reads it, then the actual KPI of its `horizon` periods, then each segment as its first period and its number of periods | per segment its first period, its periods, the actual KPI over them, and the summaries of the baseline, the multiplier and the uplift (MODEL.md "Evaluation of an event"); `ERROR_PLAN` for a segment outside the plan or an actual KPI that is not finite; `ERROR_INPUT` for a segment that is not a pair of whole numbers |
| `mmm_period_curves(periods)` | the `periods` periods of a set (whole numbers, from 0), then the multipliers | per channel with spend in the set its index, its spend in the set and the end of the spend seen, then per multiplier the summaries of the curve and of the next unit's return (MODEL.md "Response curves over periods"); `ERROR_PLAN` for a set that is empty or holds a period outside the data, or a multiplier below 0 or not finite; `ERROR_INPUT` for a period that is not a whole number or more periods than the input |
| `mmm_period_trial(periods)` | the `periods` periods of a set (whole numbers, from 0), then one multiplier per channel | per channel with spend in the set its index, its spend in the set, the end of the spend seen and its multiplier, then the summaries of its curve, its change against the present spend and its next unit's return; then the summary of the total change, added draw by draw, and the present and tried spend of those channels together (MODEL.md "Response curves over periods", "Trying amounts"); `ERROR_PLAN` as `mmm_period_curves`; `ERROR_INPUT` for a period that is not a whole number or not one multiplier per channel |
| `mmm_spans()` | each span as its first period and its number of periods | per span its first period, its periods, its KPI, each channel's spend in it, the summary of the baseline in it, and per channel the summaries of the contribution in it, of the contribution of its activity, of its ROI and of its share (MODEL.md "Results over a span"); `ERROR_PLAN` for a span outside the data; `ERROR_INPUT` for no spans or a span that is not a pair of whole numbers |
| `mmm_check_windows(start, length, periods_per_year)` | the declared periods, each its first day and its number of days | the first day of each check window, the latest first; `ERROR_PLAN` for an event of no days; `ERROR_INPUT` for a negative `start`, `periods_per_year` below 1 or a declared period that is not a pair of whole numbers (a declared period may start before the data) |
| `mmm_event_pace(start)` | a channel's series | its pace before day `start`: the mean of up to `EVENT_PACE_DAYS` days before it, 0 with none (MODEL.md "Evaluation of an event"); `ERROR_INPUT` for a negative `start` |
| `mmm_event_label(n_times, periods_per_year, kpi_like)` | the 5% and 95% points of the multiplier of each check window; `kpi_like` 1 when a control of the event's model is mostly the KPI again over the days fitted, else 0 | the label (0 high, 1 medium, 2 low), its flags as bits (`short_history` 1, `no_check_windows` 2, `check_windows_off` 4, `check_windows_wide` 8, `kpi_like_control` 16) and the number of check windows off |
| `mmm_next_move(horizon, seed_high, seed_low)` | the plan as `mmm_forecast` reads it | each channel's ratio of the width of its interval after to before (MODEL.md "Next move"), the effective draws, the number of draws, the flags of the next move as bits (`few_effective_draws` 1, `form_changes` 2), and the highest label they allow (0 high, 1 medium, 2 low) |
| `mmm_fit()` | | `T + 4`: the mean expected KPI in each period, then R², MAPE, the periods MAPE leaves out, wMAPE (MODEL.md "Model comparison") |
| `mmm_fit_metrics()` | the actual KPI then the fitted KPI, as many values each: an even number of at least 2 | 4: R², MAPE, the periods left out, wMAPE; for the periods held out |
| `mmm_holdout_length(n_times)` | | the number of last periods held out |
| `mmm_limits()` | | 26: the CSV reader's largest file in bytes, rows, columns, field length and cells; the first and last year of a date; the fewest periods of a table; the most channels a split makes; the reliability labels' fewest active periods, interval ratios for medium and low, share of divergent transitions for low, and fewest data points per effect; the most values a split column may have to be listed for grouping; the calendar share of `seasonal_overlap` and the median contribution share of `small_effect`; the days of an event's pace, the most check windows, their band, the check windows off for low, the periods of a year of days, and the widest check window that can tell; the correlation with the KPI of a KPI-like control; the change of an event's multiplier from which a control moved with it; the most geos of a geo model (`MAX_GEOS`). `npm/src/limits.ts` (`LIMITS`) holds a copy for the page's messages, checked against this export |
| `mmm_default_reallocation()` | | 2: how far each channel may move from its present spend, as a fraction of it, and the number of steps (MODEL.md "Budget reallocation") |

The sources of `mmm_prepare`, packed (FORMATS "Data preparation" and "Channels" say what each is):

```
list of sources:   string name, u8 role (0 kpi, 1 spend, 2 media, 3 reach, 4 frequency, 5 control),
                   u8 granularity (0 day, 1 week, 2 month), list of i32 days, list of f64 values
list of channels:  string name, list of strings spend, list of strings media,
                   optional string reach, frequency (the sources),
                   string kind, flag outcome
list of controls:  string source, flag mean, flag search_volume
list of intervals: string name, list of (i32 first day, i32 last day)
flag kpi_outcome
flag daily
```

The prepared table it writes:

```
u8 period (0 day, 1 week, 2 month), f64 periods_per_year, list of i32 starts, list of f64 kpi
list of channels:  string name, u8 variable (0 media, 1 reach_frequency), u8 effect (0 roi, 1 share),
                   list of f64 spend, list of f64 media, flag then list of f64 frequency,
                   list of u8 flags (0 reported_outcome, 1 no_search_volume, 2 demand_harvesting, 3 reported_kpi),
                   list of i32 delivery_without_spend, list of i32 spend_without_delivery
list of controls:  string name, list of f64 values
list of strings left_out, list of (string source, i32 days) dropped_days, list of strings spread,
list of (string channel, u8 role (1 spend, 2 media), i32 days) overlap_days
```

The input of `mmm_prepare_geo` ("Geography") is that of `mmm_prepare`, then:

```
per source:        flag, then when it is 1: list of strings geos, list of i32 the index of each row's geo
population:        list of strings geos, list of f64 populations (NaN for a blank)
list of groups:    string geo, string the geo it is put in
flag country
```

and its output, whose table has the layout above, every series `G x T` values in layout order (MODEL.md "Geography", "Data") or `T` for a national one:

```
list of strings geos, list of f64 populations (both empty for a national table),
list of strings ignored_population, list of i32 national_only (positions in the table's channels),
the prepared table
```

Names stay on the page once the table is made: the model's exports take the series in order.

Comparing models on the periods held out takes two instances or two models in turn: the model of the first `T - mmm_holdout_length(T)` periods, with the configuration of the whole, is sampled and given the actual last periods as its plan; `mmm_fit_metrics` compares the mean expected KPI of that forecast with the actual KPI.

The summary of the pooled chains. A summary is 4 f64s: mean, 5%, 50% and 95% points (MODEL.md "Results"). A level is 0 high, 1 medium, 2 low; a flag word has bit `k` set for the `k`-th flag of MODEL.md "Reliability labels" in the order `few_active_periods`, `low_variation`, `collinear`, `reported_outcome`, `no_search_volume`, `prior_dominated`, `wide_interval`, `moderate_interval`, `not_converged`, `divergent_transitions`, `many_divergent_transitions`, `seasonal_overlap`, `season_unchecked`, `small_effect`, `demand_harvesting`, `reported_kpi`, `negative_baseline`, `trades_off` (MODEL.md "Layers"; the summary never sets it), `kpi_like_control`.

1. The baseline, `T` summaries.
2. The contributions, `C` channels of `T` summaries.
3. Per channel: contribution, ROI, share, marginal ROI, then its response curve, `M` summaries.
4. The run, `10 + k` f64s: the data level, the points per effect, the divergent transitions of all chains, the number of draws, the run's flag word, the number `k` of KPI-like controls and their indices (`kpi_like_controls`, over all the periods), the baseline share (a summary).
5. Per channel, 10 f64s: its label, its flag word, contraction, interval ratio, `rhat`, `ess_bulk`, active periods, variation, largest correlation and the channel it is with.

The layers of the pooled chains (MODEL.md "Layers"), `G` the largest group plus one:

1. The pooled ROI of each group from 0 to `G - 1`, a summary each (not a number for a group without a channel with spend).
2. The pooled ROI of every channel, a summary, then the lowest label of the channels with spend (low when there is none).
3. Per channel, 3 f64s: the lowest correlation of its effect draws with another channel of its group (not a number when none), that channel (-1 when none), and 1 when they trade off, else 0.

## Worker messages

The page compiles the engine wasm once (`Engine.start`, which fetches `engine.wasm` or takes it as bytes or a compiled module) and starts workers from it: one for files, tables and summaries, and one per chain while a run lasts. A worker loads `{type: "init", module}` once, then answers `{type: "call", id, op, ...}` with `{type: "result", id, value}` or `{type: "result", id, error: {name, message, code, detail}}`, and sends `{type: "progress", id, done, total}` while a chain runs, at most every 1% of its transitions. Unknown messages are ignored on both sides; draws travel as transferred `Float64Array` buffers. `code` is the name of the engine's error code (`input`, `data`, `channel`, `scale`, `knots`, `output`, `plan`, `csv`, `prepare`; "Engine exports") and `detail` what `csv` and `prepare` carry.

| `op` | Arguments | Value |
| --- | --- | --- |
| `readCsv` | `bytes` of the file, `encoding?`, `delimiter?`, `preview?` (the data rows returned as text, by default `CSV_PREVIEW_ROWS` = 20 of the glue) | the file's encoding, delimiter, counts, header and first rows; the worker keeps its rows |
| `readNumbers`, `readDates` | `column` | the column of the kept file |
| `split` | `column`, `days`, `values`, `groups?` (pairs of a value and the channel it goes to) | names, days, one series per name |
| `splitValues` | `column`, `values` | the distinct values of the column with the total of `values` over each, for grouping them |
| `dropCsv` | | the kept file is forgotten |
| `prepare` | `spec` | the prepared table |
| `readGeos` | `column` | the distinct geos of the column in the order they appear, and the index of each data row's (`mmm_read_geos`) |
| `splitGeos` | `column`, `geoColumn`, `days`, `values`, `groups` (as `split`) | names, and per name its rows, one per day and geo: days, geos (as `readGeos` gives them), values (`mmm_split_geos`) |
| `prepareGeo` | `spec`: that of `prepare`, each source with its `geos` (as `readGeos` gives them, or null), with `population` (`geos`, `values`, one per row of its file), `groups` (pairs of a geo and the geo it is put in) and `country?` | `table`: the prepared table with `geos` and `population` and a row per geo in each series that is not national, or a national one as `prepare` gives it; `ignored_population` ("Geography") |
| `quick` | `model` | the quick estimate |
| `quickResults` | `model` | the quick estimate, and each channel's contribution, ROI and share at it |
| `chain` | `model`, `settings` (`seed`, `chain`, `warmup`, `draws`, `targetAccept`) | the chain's draws, divergent transitions and step size |
| `summarise` | `model`, `chains` (draws and divergent transitions), `multipliers` | the results with every channel's reliability |
| `defaultReallocation` | | the default range and steps of a reallocation |
| `defaultPriors` | `variable` | a channel's default priors |
| `priorSteps` | | the steps offered for the carryover and the saturation (MODEL.md "Priors as they are asked") |
| `roiPriorFromRange` | `low`, `high` | the ROI prior whose middle 90% is that range, or null |
| `roiPriorFromEstimate` | `estimate`, `standardError` | the ROI prior from an experiment, or null |
| `roiPriorReading` | `prior`, `value` | the middle 90% of an ROI prior and the probability of an ROI above `value`, or null |
| `paidTotalPrior` | `kpiTotal`, `spendTotals` | the ROI prior of the channels with spend of a count KPI without a value per unit, or null |
| `recurringPeaks` | `kpi`, `periodsPerYear` | the periods of the year in which the KPI rises every year, as runs of bins (`mmm_recurring_peaks`) |
| `calendarShares` | `series`, `periodsPerYear` | the calendar share of each series (`mmm_calendar_share`), for a diagnosis before any run |
| `controlCorrelations` | `kpi`, `controls` | per control its correlation with the KPI and whether it is mostly the KPI again (`mmm_control_correlations`), for the roles proposed and a diagnosis before any run |
| `reallocate` | `model`, `chains`, `options` (`budget?`, `lower?`, `upper?`, `steps?`) | the budget used; per channel its name, spend before and after, steps, contribution before and after and ROI after; the totals before and after and the uplift |
| `forecast` | `model`, `chains`, `plan` (`horizon`, `controls`, `media`, `frequency`, `noiseSeed`) | which controls were assumed at their mean; the baseline, contributions, expected and predicted KPI per period; the channel totals, uplift, expected and predicted totals (predicted null without a seed) |
| `eventEffect` | `model`, `chains`, `plan` (`horizon`, `controls`, `media`, `frequency`, `actual`, `segments`, `seed`) | per segment its first day, its days, the actual KPI and the summaries of the baseline, the multiplier and the uplift (`mmm_event_effect`) |
| `periodCurves` | `model`, `chains`, `periods`, `multipliers` (at most `MAX_MULTIPLIERS`, 101) | per channel with spend in the set what `mmm_period_curves` writes; the package adds each channel's label from the run |
| `periodTrial` | `model`, `chains`, `periods`, `multipliers` (one per channel, at most `MAX_MULTIPLIERS`) | what `mmm_period_trial` writes; the package adds each channel's label from the run |
| `spans` | `model`, `chains`, `spans` (each `[first, periods]`) | per span what `mmm_spans` writes; the package adds each channel's label from the run |
| `eventPace` | `series` (lists of numbers), `start` | per series its pace before day `start` (`mmm_event_pace`) |
| `checkWindows` | `start`, `length`, `declared`, `periodsPerYear` | the first days of the check windows (`mmm_check_windows`) |
| `eventLabel` | `nTimes`, `periodsPerYear`, `checks`, `kpiLike` | the label, its flags and the check windows off (`mmm_event_label`) |
| `nextMoves` | `model`, `chains`, `plans` (each `horizon`, `controls`, `media`, `frequency`, `seed`) | per plan, per channel the ratio of the width of the interval of its effect after the plan to before, on the log scale; the median effective draws and the number of draws; the flags and the highest label they allow (`mmm_next_move`); the draws are pooled once |
| `fit` | `model`, `chains` | the mean expected KPI per period and R², MAPE, the periods MAPE leaves out, wMAPE |
| `holdout` | `model` | the number of periods held out and the model of the periods before them, with the baseline of the whole; null when those periods cannot make a model (`data`, `channel`, `scale` or `knots`) |
| `holdoutFit` | `model`, `holdout` (`length`, `model`), `chains` of the holdout's run | the mean expected KPI of the periods held out, forecast from their actual media, frequency and controls, and its metrics against the actual KPI |
| `resultFile` | `source` (`model`, `results`, `sampler`, `engine?`, `table?`), `level` | the result file ("Result file") |

A `model` is national or of geos. A geo model (`GeoModel`) has a KPI with a row per geo, which is what tells it apart, `population` (one number per geo), and each control and channel as one national series or a row per geo; it has no names of geos. A row of another length, or a population missing, is refused with an error. Every message that takes a model takes either, but `nextMoves` and `eventEffect`, which the engine refuses for a geo model (`input`): `Engine.nextMoves` and `Engine.evaluateEvent` reject with `GeoModelError` before anything is sent, and an event is evaluated on the files summed to the country (`country`). What comes back is the country's, in the shapes of a national model, and so is the `plan` of a forecast, whose control is null when it has a row per geo; `holdoutFit` makes its plan so (MODEL.md "Results of a geo model").

The plans take the draws of a run with its model and pool them in the worker each time: a run an application read back from its storage needs nothing else.

The bytes of a file are decoded in the worker ("Input files": a byte-order mark, else UTF-8, else Shift_JIS) and given to the engine as UTF-8. Cancelling a run terminates its chain workers at once: a chain that did not finish leaves nothing.

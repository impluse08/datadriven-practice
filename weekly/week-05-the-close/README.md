# Week 5: The Close

*A payments company is closing its books. The numbers come out of 30 nightly copies of its production database, and the landing does not keep them for long.*

[The Gauntlet on DataDriven](https://datadriven.io/community/week-5)

You're a data engineer at a card payments company. Every night, a job copies the day's changes from its database into 3 raw tables, which keep only recent copies. Finance is closing its books through 2026-10-12 and needs 1 clean row per payment. Write the DAG that builds that table from 2026-09-18 to 2026-10-17: it runs on the schedule you set, and each run sees only what the raw tables hold then.

## Result

| | |
|---|---|
| Score | 0.7408 |
| Rank | #3 of 13, top 23% |
| Points | +120 |
| Rows built | 149,954 of 155,981 |
| Work per raw row | 3.4x median |
| Statements | 4 |
| Scored | 2026-10-18 |

8,672 rows matched no record. Together they cost 17,344 points.

## Columns

| Column | Correct | Wrong | Missed |
|---|---:|---:|---:|
| `amount_usd` | 70% | 18,678 | 28,131 |
| `status` | 75% | 12,042 | 27,110 |
| `merchant_country` | 77% | 825 | 35,383 |
| `captured_at` | 79% | 0 | 32,296 |
| `order_ref` | 83% | 6,169 | 20,630 |
| `payment_id` | 96% | 0 | 6,027 |

## What the tables held

Every condition in the data, ordered by what it cost. "Handled" means its records came through about as well as the rest of the run.

| Condition | Of tables | Recovered | Handled |
|---|---:|---:|:---:|
| Copied on more than 1 night | 45.0% | 74% | no |
| Last row lacks older fields | 45.0% | 67% | no |
| Created on a day with no rate | 24.0% | 80% | yes |
| Words of the other gateway | 16.0% | 69% | no |
| Ids cased by 1 app | 5.0% | 14% | no |
| Major units, not minor | 15.0% | 68% | no |
| Epoch time in a text field | 14.0% | 63% | no |
| Ids that lost their zeros | 14.0% | 71% | no |
| NULL landed as text | 30.0% | 78% | yes |
| Old rows in a newer batch | 25.0% | 62% | no |
| Camel case key in the JSON | 12.0% | 67% | no |
| Landed after the run time | 10.0% | 78% | yes |
| Times in a local offset | 14.0% | 83% | yes |
| 2 rates for 1 day | 10.0% | 80% | yes |
| More 0 and 3 place money | 11.5% | 80% | yes |
| A seller gone from the copy | 9.0% | 80% | yes |
| UTC time, spelt 3 ways | 8.0% | 76% | no |
| 0 and 3 decimal currencies | 12.0% | 81% | yes |
| Fixed by hand, same stamp | 16.0% | 84% | yes |
| A seller that went live | 8.0% | 81% | yes |
| A seller that moved | 7.0% | 79% | yes |
| Country cased or padded | 9.0% | 80% | yes |
| Status casing and padding | 8.0% | 80% | yes |
| Same row twice in 1 batch | 8.0% | 80% | yes |
| Blank refs that hold text | 8.0% | 67% | no |
| A night the copy never came | 3.0% | 80% | yes |
| JSON cut at the field width | 0.6% | 80% | yes |

### Why these happen

**Copied on more than 1 night.** The copy job takes every payment that changed that day, so a payment appears once per night it changed. The table is a history of states, and the row finance wants is the last of them.

**Last row lacks older fields.** The service that records a dispute or a capture saves the columns it owns and leaves the rest empty. The payment's newest row is then missing values an older row of the same payment still holds, and taking the newest row whole throws them away.

**Created on a day with no rate.** Rates are published on business days and payments happen every day. A join on the date finds nothing for a Saturday, and the amount needs the last rate published before it.

**Words of the other gateway.** A second processor was added through an acquisition and kept its own vocabulary: authorised, refused, cancelled, chargeback. Both write to the same column and nobody mapped one onto the other.

**Ids cased by 1 app.** One service writes the payment id the way its API received it, upper case or padded. The states of 1 payment then sit under 2 keys: a partition on the raw text splits it into 2 payments, each with part of the history.

**Major units, not minor.** The amount column held decimal currency before it held minor units. Rows written by the old code path were never rewritten, so the same column carries 12.50 and 1250 for the same money.

**Epoch time in a text field.** The oldest service stores time as a count of seconds since 1970, and its newer build as milliseconds. As text a count sorts before every date, so the row it stamps looks like the payment's oldest state however recent it is.

**Ids that lost their zeros.** One loader inferred a number from the id and dropped its letter and leading zeros; another lower-cased it. The merchant is the same, and an equality join no longer finds it.

**NULL landed as text.** A text dump has to write NULL somehow, and each export tool picks its own marker. Loaded into a text column the marker is a value like any other, so a missing time is no longer NULL.

**Old rows in a newer batch.** After a failed night, an extract of an old window is run again by hand and lands under a new batch. The newest batch then holds an older state of the payment, and load order stops meaning recency.

**Camel case key in the JSON.** The mobile client serializes its fields in camel case. Its payments carry the same order reference as every other, 1 key name away from where a reader looks.

**Landed after the run time.** The copy job runs while production is quiet and the morning run starts at 03:00. A night the job ran long landed after the run had started, so that night's rows are first seen by the run after, under the earlier night's batch date. A pipeline that takes only tonight's date never sees them; one that takes whatever landed since its last run does.

**Times in a local offset.** A regional service writes times in its own offset. As text, 03:30+05:30 sorts after 01:00+00 although it happened earlier, and its calendar day is not the UTC day the rate is keyed by.

**2 rates for 1 day.** A rate published wrong is published again in a later batch, and a history that keeps both rows has 2 for the date and currency. A join returns both, and the earlier one is the wrong one.

**More 0 and 3 place money.** ISO 4217 has more currencies that are not hundredths than the 2 everybody remembers: the won and the Chilean peso have no minor unit, and the Bahraini, Omani and Jordanian dinars have 3 decimals. A rule written for JPY and KWD alone is off by 100 or by 10 on these.

**A seller gone from the copy.** A merchant deleted from the source is simply absent from every later copy, and the landing holds only the latest. The night it was still there is the only night its row could be kept.

**UTC time, spelt 3 ways.** Each service formats a timestamp with its own library: a T and a Z, a full +00:00, fractional seconds. All of them are the same instant, and a text comparison or a fixed position treats them apart.

**0 and 3 decimal currencies.** Minor units are not always hundredths. The yen has none and the Kuwaiti dinar has 3 decimals, so a division by 100 is right for most currencies and wrong by 100 or by 10 for these.

**Fixed by hand, same stamp.** Operations corrects stuck payments with a direct statement that bypasses the application, so updated_at does not move. 2 rows then share a timestamp, and only the batch says which is later.

**A seller that went live.** A merchant integrates against production flagged as a test, then goes live and the flag flips. Its early snapshots still say test, so asking whether it was EVER a test merchant drops a real one.

**A seller that moved.** The merchants table is copied whole every night, so a merchant that moved is under one country on the nights before the move and the other after. Finance wants the country on the day of the payment, which only that night's copy holds, and the landing keeps only the latest.

**Country cased or padded.** Country was typed into an onboarding form for years before it became a picklist. The older merchants carry whatever was typed, in whatever case.

**Status casing and padding.** Status is free text in the source, and 3 services write it. Each cases and pads the word its own way, so the same state arrives under several spellings.

**Same row twice in 1 batch.** A night's load that dies partway is started again and writes its rows a second time. The 2 copies are identical but for the load time, so anything keyed on the row's own values finds both.

**Blank refs that hold text.** A checkout with no order sends whatever its form held: an empty string, a dash, N/A. Inside JSON those are values, and only the reader can decide that they mean nothing.

**A night the copy never came.** The merchant copy failed on some nights and the landing stayed empty until the next one came. A pipeline that reads the night's copy as the state of the merchants that night finds none; one that keeps the night before, or checks the copy before it trusts it, knows better.

**JSON cut at the field width.** The landing column for metadata has a fixed width, and the load cuts what does not fit. What is left is not JSON, and a JSON function handed it raises and takes the whole task with it.

Concepts exercised: sqlBasicTypes, sqlCaseWhen, sqlCast, sqlCoalesce, sqlConcat, sqlConditionalAgg, sqlCte, sqlDateFormat, sqlDateTrunc, sqlDateVsTimestamp, sqlExtract, sqlGroupBy, sqlInList, sqlIsNull, sqlJsonExtract, sqlLeftJoin, sqlLength, sqlLimit, sqlLowerUpper, sqlMinMax, sqlMultipleJoins, sqlMultipleWindows, sqlNullif, sqlOrderBy, sqlPartitionBy, sqlRowNumber, sqlSelectFrom, sqlSelfJoin, sqlStringBuilding, sqlSubqueryCorrelated, sqlSubqueryScalar, sqlSubstring, sqlSumAvg, sqlTimestampType, sqlTrim, sqlWhere, sqlWindowDedup

## Submission

The DAG that was graded is in [`dag.sql`](./dag.sql).

# Pattern analysis: judging what's working

<!-- Adapted from blacktwist/social-media-skills (skills 1.0.0 to 1.2.0) @ 4f85b07069983b3b0b9bbe6519fed7017edcce81, skills/content-pattern-analyzer-sms with parts of skills/performance-analyzer-sms and skills/optimization-advisor-sms, MIT License, Copyright (c) 2026 Social Media Skills Contributors. See README.md. -->

A method for finding which topics, formats and habits actually work for one account, from that account's own posts. It's upstream's pattern method, aligned with the test method in section 5 of `C:\Users\you\vibecode\style-notes\documentation\04_PUBLIC_VOICE_RESEARCH.md`. Where the two disagree, the research wins.

Use it when someone asks "what's working", "what should I post more of", "is this format worth keeping", or when a test run (style-notes's 20 to 30 posts, viral's 30 posts in 30 days) reaches its review point.

## 1. Expect noise

With a small network, one post's numbers swing with timing, topic and luck. A single strong post isn't a pattern. Say so up front, every time.

## 2. Sample size

| Posts | What you can say |
|---|---|
| Under 10 | Nothing about patterns. Say why and keep collecting. |
| 10 to 14 | Patterns are unreliable. Report them as hunches, with that caveat in the first line. |
| 15 to 29 | Directional. Good enough to pick the next experiment, not to drop a format. |
| 30 or more | The target. The research says judge only after about 20 to 30 posts, posted steadily for 6 to 8 weeks. |

Each finding names its own n. "Story posts beat the median" from 3 story posts is a hunch, whatever the total sample is.

## 3. The baseline is your own median

- Compare every post with the account's **own median**, never with platform averages or other people. Upstream uses the mean. The research uses the median, which one viral post can't drag around. Use the median.
- Don't cite industry benchmarks unless someone asks for an outside comparison.
- When you compute an engagement rate, upstream's formula is `(reactions + comments + reposts + saves) / impressions x 100`. Compare rates, not raw counts: 50 likes from 500 impressions beats 200 likes from 10,000.

## 4. Judge on the right people, not raw impressions

Raw impressions and reactions are the easiest numbers to read and the least useful. For Ricardo's goals (jobs and freelance work in game audio), track these first:

- **Members reached** (distinct viewers), not impressions.
- **Replies from the people he wants to reach:** game audio and game dev people, and people in hiring roles.
- **Profile views the following week.**
- **Connection requests from target roles, and DMs.**
- **Viewer demographics** per post, to check the audience is the right one.

The real outcome is conversations started with people he wants to talk to. For another account, swap in its own goal, but keep the rule: name the people who matter, and count them.

**Don't count friends' reactions in the first hour as a win.** They say nothing about strangers. Mark them in the sheet so they can be left out.

## 5. Labelling posts

Label each post as it goes out, not afterwards from memory. Manual template (one row per post):

| Field | Notes |
|---|---|
| Post | One-line summary |
| Date and time | In the account's own time zone |
| Platform | |
| Format | Single post, thread, image, video, carousel, document, poll |
| Topic | The content pillar it belongs to |
| Hook type | A label from the list below |
| Length | Short (under 280 characters), medium (4 to 8 sentences), long (9 or more, or a thread) |
| Tone | Educational, personal, story, opinion, promotional, conversational |
| The one change | What this post tested, or "none" |
| Impressions | |
| Members reached | |
| Reactions | |
| Comments | |
| Reposts | |
| Saves | |
| Replies from target people | Count, with who |
| Friends' first-hour reactions | Count, to leave out |
| Profile views next week | |
| Connection requests and DMs | From target roles |

A CSV export or screenshots work too, as long as the labels get added.

### Hook type labels

These names describe how a post opened. They're **labels for analysis, never a recipe for writing.** Nobody should pick a hook type from this list and write to it. How a post opens comes from the voice spec and the actual material.

Question, bold claim, number or statistic, story opening, contrarian take, how-to, list preview, direct address, empathy, before and after, confession.

## 6. The seven dimensions

Look at each one. For each, compare every category's median with the account's overall median, and rank them.

1. **Topic.** Which topics beat the median, and which fall short? For one that falls short, ask whether it's the topic or how it was done.
2. **Format.** Which format does best? Do some formats work only for some topics? Look for format and topic pairs that keep winning.
3. **Time.** Day of week and time of day. Find dead zones that keep losing. Watch for **recency bias** (see below).
4. **Length.** Short, medium and long. Check whether length interacts with format, since a long thread and a long single post can behave very differently.
5. **Hook type.** Which labels go with the posts that worked? Flag it if the account opens the same way every time. That's a variable nobody has tested, not an instruction to vary it for its own sake.
6. **Tone.** Which tone draws replies from the right people? Check whether the account's usual tone matches what its audience responds to.
7. **Platform.** For the same idea posted in more than one place, compare the results. Find the platform that returns the most per post for the stated goal, and flag content that was moved across without being adapted.

### Recency bias

Recent posts look worse because they haven't had time to collect their numbers. Leave out anything posted in the last few days, or flag it in the report when it affects a finding.

### Reach versus resonance

Separate two failure modes:

- **High reach, low resonance:** lots of people saw it and few of the right people replied. The content reached people but didn't connect.
- **Low reach, high resonance:** few saw it, but the people who did replied or saved it. The idea works, and distribution is the problem.

They need different fixes, so never merge them into one "it underperformed".

## 7. Gaps are experiments

A topic, format or pairing the account hasn't tried isn't a failure. It's an untested option. Frame every gap as an experiment, with this card:

```
Experiment: [the one thing that changes]
Hypothesis: If I [change], then [the metric that matters] improves, because [evidence from this account's own posts].
Test: [N posts] over [weeks]. Everything else stays the same.
Keep it if: it beats the account's median in about 3 of 4 posts.
Drop it if: it doesn't, after the planned posts.
```

Rules for every experiment:

- **Change one thing at a time** (post type or opening style, not both), and label each post with what it tested.
- **A result is a signal only if it repeats.** A format that beats the median in about 3 of 4 posts is worth keeping.
- **Name the metric before posting.** It's one of the "right people" measures from section 4, never raw impressions.
- **Never write an expected multiplier into the card** ("2x saves", "30% more comments"). Nobody knows the size in advance.

## 8. Confidence

State it honestly. Under 15 posts, or data typed in by hand from memory, says so in the first line: "This is based on 8 posts. Treat it as an experiment, not a pattern." A calibrated "this looks promising, test it" is worth more than false certainty. Where two separate reads point the same way (two dimensions, or two platforms), confidence goes up, so say that too.

## 9. The report

Lead with patterns, not tables of numbers. Keep each pattern to under 4 sentences.

```
## Content pattern analysis: [date range]

Posts analysed: [N] (excluded: [n recent], [first-hour friend reactions left out])
Baseline: median [metric] = [value]
Confidence: [High / Medium / Low], because [sample size and data source]

### Do more
Pattern: [named clearly, e.g. "the workshop notebook posts"]
Evidence: [n posts, how often they beat the median, who replied]
Why it works: [a specific reading, not a generic one]

### Do less
Pattern: [named clearly]
Evidence: [n posts, how often they fell short]
Why: [reach or resonance problem, and the likely cause]

### Experiment with
[2 to 4 experiment cards from section 7]

### Key takeaway
[1 or 2 sentences: the single most important change, and what will confirm it]
```

## What was left out

- Upstream's BlackTwist "Path A" data pull and its `get_recommendations` input. Data comes from the manual template or the platform's own export.
- Every invented number in upstream's examples ("3x your average", "2 to 3x engagement", "40% better").
- Upstream's quick wins that are really engagement bait: "add 'save this for later'", "end every thread with a question", "start every post with a number".
- Fixed posting-time rules. Time is one of the seven dimensions, judged from the account's own data.

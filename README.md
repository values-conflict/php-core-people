# php-core-people

Builds `data/authorities.json`: a dataset of people with official standing in the PHP project, with their GitHub usernames, so they can be recognized when they show up in GitHub threads.

```console
$ export GITHUB_TOKEN=...   # optional, but a first run without it takes hours
$ ./sync-authorities.sh
```

It needs `bash`, `curl`, `git`, and `jq` (1.7 or newer), and nothing else.

## Why?

`wiki.php.net` (where RFC votes happen) and the `EXTENSIONS` file only know `php.net` usernames, while GitHub threads only know GitHub handles.  Nothing publishes the mapping, so we derive it from places where both show up together (commit emails), and fall back to display names, a few other public hints, and a hand-maintained `data/overrides.json` when that is not enough.

## Personal data

The output is a list of real people: names, `php.net` usernames, GitHub handles, roles, and a count of RFCs voted on (never who voted which way).  It never contains email addresses.  Commit emails do get fetched, but they only live under `.cache/`, which stays local.

Everything personal lives in `data/` (the dataset, its report, and your overrides), and `data/` is gitignored on purpose: a checkout contains only the pipeline, and you generate the data yourself.  Use `excluded` in `data/overrides.json` to leave people out entirely (see below), and think twice before publishing anything from `data/`.

## Output

```json
{
	"generatedAt": "2026-11-20T00:00:00Z",
	"people": [
		{
			"displayName": "Some One",
			"extensions": [ "mysqli" ],
			"githubUsernames": [ "someone", "someone-else" ],
			"lastCommitDate": "2026-03-01",
			"phpNetUsername": "someone",
			"rfcVotesCount": 7,
			"roles": [ "php-src-committer", "rfc-voter", "extension-maintainer", "php-org-member" ]
		},
		{
			"displayName": "Other One",
			"extensions": [],
			"githubUsernames": [],
			"lastCommitDate": null,
			"phpNetUsername": "other",
			"rfcVotesCount": 3,
			"roles": [ "rfc-voter" ]
		}
	]
}
```

Each person is listed once, however many GitHub accounts they have (none, for someone we could not tie to a GitHub account).  Keys are sorted and nothing else varies between runs except `generatedAt` (pin it with `SOURCE_DATE_EPOCH`), so diffs show real changes.

- `githubUsernames` -- the person's GitHub logins, the primary one first (empty when we found none); a login is never in two people
- `phpNetUsername` -- their `php.net` username, or `null` for someone known only from GitHub
- `displayName` -- see below

- `php-src-committer` -- appears as the committer of a `php/php-src` `master` commit in the window (`--commits-since`, default 3 years), other than `web-flow`
- `rfc-voter` -- cast a vote on a closed ("Accepted", "Implemented", or "Declined") RFC since `--rfc-since` (default 2 years); `rfcVotesCount` is the number of such RFCs
- `extension-maintainer` -- listed with a `@php.net` address and no closed date range in `EXTENSIONS`
- `php-org-member` -- a public member of the `php` GitHub organization
- `lastCommitDate` -- newest commit in the window that the person authored or committed, with any of their accounts

The roles, `extensions`, and `rfcVotesCount` add up across all of a person's accounts, and people are sorted by their primary login (without any last, by `php.net` username).  There is no key to look someone up by, since a person can be known by several handles, so index by whichever one you have:

```console
$ jq --arg login SomeOne '.people[] | select(any(.githubUsernames[]; ascii_downcase == ($login | ascii_downcase)))' data/authorities.json
```

`data/resolution-report.json` is written beside the dataset every run, and records which step resolved each `php.net` username (see below), which is the thing to read when reviewing name matches, and where each `displayName` came from.  Its `parameters` key remembers the windows you asked for (see below) and records the dates they actually came to.

## Display names

`displayName` is the first of these that exists:

1. `displayNames` in `data/overrides.json`
2. the name `people.php.net` shows for the person's `php.net` username
3. the person's GitHub profile name
4. the name they used in recent `php-src` commits

Only names with more than one word count for steps 3 and 4 (a lone "Dmitry", or a handle typed into the name field, proves nothing), and `null` means none of them had one.

"Recent" means the commits in the 180 days before the person's newest commit, counted across all of their accounts: that picks a rename up within months, and a short-lived `git config` accident cannot outvote the real name.  With fewer than 3 commits in that window (most people), the name they used most over the whole commit window decides instead.  GitHub profile names win over commit names because people keep them current, but that is also where "G. Caruso" beats "Gabriel Caruso", so pin the ones you disagree with in `displayNames`.

## Tracking changes over time

Since `data/` is gitignored here, you can make it a repository of its own (`git -C data init`) and track the output there.  A run leaves `authorities.json` alone when nothing but `generatedAt` would change, so `git status` in `data/` only ever shows real changes (and `generatedAt` means "when the data last changed").

The built-in time windows slide with the calendar, which nudges the counts at their edges every day, so see below for how to make them stick.

## Time windows

Two independent windows decide what counts: `--commits-since` (default `3 years`) for `php-src` commits, and `--rfc-since` (default `2 years`) for RFC votes.  Both take the same kind of value:

- `YYYY-MM-DD` -- a fixed date, which never moves
- `N days`, `N weeks`, `N months`, or `N years` -- relative to today, so the window slides (`16 months`, `365 days`); a single unit only, and `days` is the exact one, since going back a month from the 31st can land a few days off

A value you pass is remembered as you wrote it in `resolution-report.json` beside the dataset (under `parameters`), and later runs into the same directory reuse it when they pass none, saying so as they go.  Pass another value to change it, or `default` to forget it and go back to the built-in default.  Values you never passed are not remembered, so they keep following the built-in defaults.  The report also records the dates the windows came to (`parameters.windows`), which explains a changed vote count or `lastCommitDate`.

## Where the data comes from

| *source* | *used for* |
| --- | --- |
| `git` history of `php/php-src` (a blobless shallow clone) | commit emails, names, dates, and who committed what |
| `GET /repos/php/php-src/commits?author=EMAIL` (or `committer=`) | turning those emails into GitHub logins |
| `GET /orgs/php/public_members` | `php-org-member` |
| `GET /repos/php/php-src/contributors` | breaking ties between display-name matches |
| `https://wiki.php.net/rfc` and the closed RFC pages | RFC voters (the `doodle__results` vote tables) |
| `EXTENSIONS` in `php-src` | extension maintainers |
| `https://people.php.net/USERNAME` | display names for `php.net` accounts |
| `GET /users/LOGIN`, `GET /repos/php/php-src/commits?author=LOGIN` | profile names and commit author names, to confirm same-handle and org-member matches, and profile names for display names |
| `https://packagist.org/packages/list.json?vendor=USERNAME` | candidate GitHub owners for accounts nothing else resolves |
| `https://gravatar.com/MD5-OF-USERNAME@php.net.json` | verified GitHub accounts on the Gravatar profile of the `php.net` address |

## Resolving `php.net` usernames

`php.net` usernames are resolved to GitHub in this order, and the first hit wins:

1. `data/overrides.json` (`phpNetToGithub`; a `null` value pins someone as having no GitHub account)
2. a `USERNAME@php.net` commit email that GitHub links to an account (the git window only covers `--commits-since`, so accounts still unmapped later get that address looked up across all of `php-src`'s history too)
3. a display name from `people.php.net` that matches exactly one GitHub account's commit names (multi-word names only, and ties are broken by the contributors list)
4. a GitHub account named like the `php.net` username whose profile name, or the author name on its `php-src` commits, equals the `people.php.net` name (a same handle alone proves nothing: `philip` is a person, but plenty of `philip`s are not that one)
5. the one public member of the `php` GitHub organization (who no `php.net` username points at yet) whose profile name equals the `people.php.net` name; if two members share the name we do not guess
6. the one owner of the Packagist packages under a vendor named like the `php.net` username whose GitHub profile name equals the `people.php.net` name (the vendor is only a candidate source, never a match by itself)
7. a GitHub account listed as a verified account on the Gravatar profile of `USERNAME@php.net` (the hash `people.php.net` shows is only that address, but a few people did register it)

Steps 2 (older commits), 4, 5, 6, and 7 only run for accounts still unmapped after everything else, most votes first, and cost about two GitHub API calls each (the profile is fetched before the commits, because GitHub answers commit searches for logins that do not exist with an HTTP 500).

For step 3 to have anything to match, accounts still unresolved after the first lookups get a second round: we ask GitHub about the commit emails (never a noreply or `php.net` one) whose git author name matches that account's `people.php.net` name.  Someone who votes on RFCs but does not commit to `php-src` with a `php.net` address often authored patches under a personal address, and that is how they get found.

## Overrides

`data/overrides.json` is yours and stays out of the repo; `overrides.example.json` shows the shape, and the script falls back to it (ie, to no overrides) when there is no `data/overrides.json`.

- `phpNetToGithub` -- pins a `php.net` username to a GitHub login (use GitHub's exact casing)
- `displayNames` -- sets the `displayName` of the person with that GitHub login or `php.net` username
- `otherGithubUsernames` -- lists more GitHub logins of the same person, under their primary login (`{ "KalleZ": [ "kallesommernielsen" ] }`), so they are one entry rather than two; a login can be listed only once, across the primary logins and the others together
- `excluded` -- `php.net` usernames or GitHub logins (any casing) to leave out of the output entirely, including the login an excluded `php.net` username resolved to (and, for a primary login, the accounts listed under it); an excluded username is not even looked up on `people.php.net`

Overrides beat the automatic steps on purpose: an override exists to fix a wrong guess, so it cannot sit behind the guess.  A pinned account's `USERNAME@php.net` commits are also attributed to the pinned login (and never looked up, which matters when GitHub's search 500s on an address).

The pipeline gets better over time, so pins age into redundancy.  To see which ones still earn their keep, run once without them and compare (the report lands next to that output, so `/tmp/resolution-report.json` here):

```console
$ ./sync-authorities.sh --overrides overrides.example.json --output /tmp/without-overrides.json
```

Any pinned username that the report now resolves to the same login by itself can be deleted from `data/overrides.json`.

## Rate limiting

Requests are spaced `--min-request-interval` seconds apart (default 1), and the GitHub API quota is watched through its response headers.  The limit itself is whatever GitHub reports for us at startup (60 anonymous, 5000 with a token, whether the token comes from `GITHUB_TOKEN` or is injected by a proxy).  When only `--rate-limit-reserve` requests remain (default: a fifth of the limit, so 12 anonymous and 1000 with a token), the script sleeps until the limit resets instead of spending them, so other tools sharing the token keep some headroom.

Only about a hundred GitHub API calls are needed on a first run (one per committer, `@php.net`, or name-matched email, plus a handful of pages), and later runs only ask about emails they have not seen.  Without a token the 60 requests per hour limit still makes a first run take a couple of hours.

Everything fetched lives under `--cache-dir` (default `.cache`, deliberately outside `data/`):

- email lookups and closed RFC pages are kept until `--refresh-cache`
- the org member and contributor listings are revalidated with `ETag`s
- the RFC index is refetched every run, because the wiki sends no validators

## Caveats

- Commits made through GitHub's squash or rebase buttons are committed by `web-flow`, so the person who clicked the button is not in the commit data.  Someone who only merges that way never shows up as a `php-src-committer` (about a quarter of recent `php-src` commits are like that).
- `EXTENSIONS` is badly out of date, and most of its maintainers carry closed date ranges, so only a handful of people qualify as `extension-maintainer`.
- Display-name matching is exact after lowercasing and stripping diacritics, so "Marcus Börger" does not match "Marcus Boerger".  Add those to `data/overrides.json`.
- Name matches are a heuristic (two people can share a name), so skim the `"via": "name"` and `"via": "handle"` entries in `data/resolution-report.json` when the data matters.
- GitHub noreply addresses carry the numeric account id, and we use it to collapse renamed accounts into the newest login we saw (so a person who was `old-name` and is now `new-name` is one entry).  If they have not committed since renaming, we can still list the old login.
- Two accounts of one person are only joined when `otherGithubUsernames` says so (apart from renames, which noreply addresses reveal).
- A person with several `php.net` usernames shows only the first (a warning says so); none are known today.
- `displayName` only takes names from `people.php.net` and GitHub profiles when the person has the corresponding account, so people we only know from commits can have a rougher name, or `null`.
- GitHub's commit search occasionally answers 500 for good on a particular email.  Such lookups are skipped with a warning, remembered as failed for a week (so they stop burning requests on every run; `--refresh-cache` forgets them), and a `data/overrides.json` entry covers for them.
- Only `master` is read; release branches get merged into it, so their committers still appear.
- `lastCommitDate` can only be as old as `--commits-since`; someone who last committed before that has `null`.

## Layout

- `sync-authorities.sh` -- the entry point
- `_fetch.sh` -- cached, paced, retrying `curl` wrappers
- `jq/` -- one small jq program per transformation step (`names.jq` is the shared name normalizer)
- `overrides.example.json` -- the shape of `data/overrides.json`, with nothing in it
- `data/` -- yours, and gitignored: `overrides.json` (you write it), `authorities.json` and `resolution-report.json` (the script writes them)
- `.cache/` -- fetched pages, API responses, and the php-src clone; gitignored, never to be published (it holds commit emails)

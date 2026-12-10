#!/usr/bin/env bash
set -Eeuo pipefail

shopt -s nullglob

dir="$(dirname "$(readlink -ve "$BASH_SOURCE")")"

usage() {
	cat <<-EOU
		usage: $0 [flags]

		Builds a JSON dataset mapping people with official standing in the PHP project to their GitHub handles.
		Re-runnable: everything fetched is cached, and only what is new (or changed) gets requested again.

		flags:
		  --output FILE                 where to write the dataset (default: $dir/data/authorities.json); resolution-report.json goes beside it
		  --cache-dir DIR               where to keep the php-src clone and fetched pages (default: $dir/.cache)
		  --overrides FILE              manual mappings (default: $dir/data/overrides.json if it exists, else the empty $dir/overrides.example.json)
		  --commits-since SPEC          how far back php-src commits count (default: 3 years)
		  --rfc-since SPEC              how far back RFC votes count (default: 2 years)
		                                SPEC is YYYY-MM-DD (fixed) or "N days", "N weeks", "N months", or "N years" (relative to today, so it slides);
		                                a SPEC you pass is remembered in resolution-report.json beside the output and reused by later runs that pass none,
		                                and "default" forgets it again
		  --refresh-cache               ignore everything cached and fetch it all again
		  --min-request-interval SECS   minimum seconds between any two HTTP requests (default: 1)
		  --rate-limit-reserve N        GitHub API requests to leave unspent (default: a fifth of the limit GitHub reports for us)
		  --help                        show this

		environment:
		  GITHUB_TOKEN   optional, raises the GitHub API limit from 60 to 5000 requests per hour
		  SOURCE_DATE_EPOCH   optional, pins "generatedAt" (for reproducible output)
	EOU
}

output="$dir/data/authorities.json"
cacheDir="$dir/.cache"
overridesFile=''
commitsSince=''
commitsSinceGiven=''
rfcSince=''
rfcSinceGiven=''
refreshCache=''
minInterval=1
rateReserve=''

options="$(getopt --name "$0" --options '' --longoptions 'help,output:,cache-dir:,overrides:,commits-since:,rfc-since:,refresh-cache,min-request-interval:,rate-limit-reserve:' -- "$@")"
eval "set -- $options"
while true; do
	flag="$1"; shift
	case "$flag" in
		--help) usage; exit 0 ;;
		--output) output="$1"; shift ;;
		--cache-dir) cacheDir="$1"; shift ;;
		--overrides) overridesFile="$1"; shift ;;
		--commits-since) commitsSince="$1"; commitsSinceGiven=1; shift ;;
		--rfc-since) rfcSince="$1"; rfcSinceGiven=1; shift ;;
		--refresh-cache) refreshCache=1 ;;
		--min-request-interval) minInterval="$1"; shift ;;
		--rate-limit-reserve) rateReserve="$1"; shift ;;
		--) break ;;
		*) echo >&2 "error: unknown flag '$flag'"; exit 1 ;;
	esac
done

for number in "$minInterval" "${rateReserve:-0}"; do
	case "$number" in
		'' | *[!0-9]*) echo >&2 "error: expected a whole number, got '$number'"; exit 1 ;;
	esac
done

# window FLAG KEY DEFAULT GIVEN SPEC: settles how far back one of the time windows reaches
# - sets windowDate (the YYYY-MM-DD it comes to today) and windowPinned (what to remember for next time, empty meaning "the built-in default")
# - a SPEC is YYYY-MM-DD (fixed) or "N days", "N weeks", "N months", or "N years" (relative to today, so it slides), and nothing fuzzier,
#   because GNU "date" would happily take "next friday" and gets compounds like "1 year 4 months" wrong
# - a flag that was not given (GIVEN is empty) inherits what the previous run into the same output directory was given, and "default" forgets it
windowPinned=''
windowDate=''
window() {
	local flag="$1"; shift
	local key="$1"; shift
	local default="$1"; shift
	local given="$1"; shift
	local spec="$1"; shift

	if [ -z "$given" ] && [ -s "$reportFile" ]; then
		spec="$(jq --raw-output --arg key "$key" '.parameters[$key] // empty' "$reportFile" 2>/dev/null || :)"
		if [ -n "$spec" ]; then
			echo >&2 "info: using --$flag '$spec', as remembered from the previous run (pass --$flag to change it, or --$flag default to forget it)"
		fi
	fi
	if [ -n "$given" ] && [ -z "$spec" ]; then
		echo >&2 "error: --$flag needs a value (YYYY-MM-DD, 'N days|weeks|months|years', or 'default')"
		exit 1
	fi
	if [ "$spec" = 'default' ]; then
		spec=''
	fi
	windowPinned="$spec"
	: "${spec:=$default}"

	windowDate=''
	local number unit
	case "$spec" in
		[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9])
			windowDate="$(date --utc --date="$spec" +%Y-%m-%d 2>/dev/null || :)"
			;;

		[0-9]*)
			number="${spec%%[!0-9]*}"
			unit="${spec#"$number"}"
			unit="${unit# }"
			case "$unit" in
				day | days | week | weeks | month | months | year | years)
					windowDate="$(date --utc --date="$number $unit ago" +%Y-%m-%d 2>/dev/null || :)"
					;;
			esac
			;;
	esac
	if [ -z "$windowDate" ]; then
		echo >&2 "error: --$flag wants YYYY-MM-DD or 'N days|weeks|months|years' (or 'default'), got '$spec'"
		exit 1
	fi
}

reportFile="$(dirname "$output")/resolution-report.json"
window commits-since commitsSince '3 years' "$commitsSinceGiven" "$commitsSince"
commitsSincePinned="$windowPinned"
sinceDate="$windowDate"
window rfc-since rfcSince '2 years' "$rfcSinceGiven" "$rfcSince"
rfcSincePinned="$windowPinned"
rfcSince="$windowDate"

if [ -z "$overridesFile" ]; then
	# the real overrides.json is personal data and lives in the (gitignored) data directory, so a fresh checkout has none
	if [ -s "$dir/data/overrides.json" ]; then
		overridesFile="$dir/data/overrides.json"
	else
		overridesFile="$dir/overrides.example.json"
		echo >&2 'info: no data/overrides.json, so using the empty overrides.example.json'
	fi
fi
if [ ! -s "$overridesFile" ]; then
	echo >&2 "error: overrides file '$overridesFile' is missing or empty (see overrides.example.json for the shape)"
	exit 1
fi
jq --exit-status '
	(.phpNetToGithub | type) == "object"
	and (.displayNames | type) == "object"
	and ((.excluded // []) | type == "array" and all(type == "string"))
	and ((.otherGithubUsernames // {}) | type == "object" and all(.[]; type == "array" and all(type == "string")))
	# a login can only belong to one person, and can only be listed once
	and ((.otherGithubUsernames // {}) | [ to_entries[] | .key, .value[] | ascii_downcase ] | length == (unique | length))
' "$overridesFile" > /dev/null \
	|| { echo >&2 "error: overrides file '$overridesFile' needs object-valued \"phpNetToGithub\" and \"displayNames\" keys, an \"excluded\" array of strings if present, and an \"otherGithubUsernames\" object of string arrays if present (with no GitHub login listed twice)"; exit 1; }

if [ -n "${GITHUB_TOKEN:-}" ]; then
	export GITHUB_TOKEN # curl reads it from its own environment
fi

cacheDir="$(readlink --canonicalize-missing "$cacheDir")"
derived="$cacheDir/derived"
mkdir --parents "$derived" "$(dirname "$output")"

source "$dir/_fetch.sh"

rfcLowerBound="$(date --utc --date="$rfcSince - 6 months" +%Y-%m-%d)"
generatedAt="$(date --utc --date="@${SOURCE_DATE_EPOCH:-$EPOCHSECONDS}" +%Y-%m-%dT%H:%M:%SZ)"

# GitHub tells us what our limit is (the token might come from the environment or be injected by a proxy, so we cannot know in advance),
# and unless --rate-limit-reserve says otherwise we keep a fifth of it unspent
primeGithubLimit() {
	local reserve="$rateReserve" status=0
	rateReserve=0 # nothing to protect until we know the limit
	fetch https://api.github.com/rate_limit "$cacheDir/api/rate-limit.json" always || status=$?
	if [ "$status" -ne 0 ] || [ -z "$rateLimit" ]; then
		: "${reserve:=20}"
		echo >&2 "warning: could not learn the GitHub API limit, assuming a reserve of $reserve requests"
	else
		: "${reserve:=$(( rateLimit / 5 ))}"
		echo >&2 "info: GitHub API limit is $rateLimit requests per hour ($rateRemaining remaining), keeping $reserve in reserve"
		if [ "$rateLimit" -le 60 ]; then
			echo >&2 'warning: that is the anonymous limit, so a first run will mostly be sleeping (a GITHUB_TOKEN raises it to 5000)'
		fi
	fi
	rateReserve="$reserve"
}

# php-src history lives in a blobless, shallow bare clone (commit metadata is all we need, and it is a few dozen MiB)
syncPhpSrc() {
	# git reads a bare date as midnight in the host's timezone, so we spell out UTC midnight to make the window mean the same everywhere
	local since="$sinceDate 00:00:00 +0000"

	local repo="$cacheDir/php-src.git"
	if [ ! -d "$repo" ]; then
		echo >&2 "clone: php-src since $sinceDate"
		git clone --quiet --bare --filter=blob:none --shallow-since="$since" https://github.com/php/php-src.git "$repo"
	else
		echo >&2 "fetch: php-src since $sinceDate"
		git -C "$repo" fetch --quiet --filter=blob:none --shallow-since="$since" origin '+refs/heads/master:refs/heads/master'
	fi

	# %as and %cs deliberately render each commit's date in its own timezone (the date its author or committer saw), so the dates in the dataset are not UTC dates
	local log
	log="$(git -C "$repo" log refs/heads/master --since="$since" --format='%H%x09%ae%x09%an%x09%as%x09%ce%x09%cn%x09%cs')"
	jq <<<"$log" --raw-input --null-input --from-file "$dir/jq/git-commits.jq" > "$derived/git-commits.json"
}

# one cheap commit search per "kind<tab>url-encoded-email" line (cached forever, so only new emails cost anything),
# then a refresh of derived/email-logins.json from everything cached so far
lookupEmails() {
	local queries="$1"; shift
	local kind encoded status failed
	while IFS=$'\t' read -r kind encoded; do
		if [ -z "$kind" ]; then
			continue
		fi
		failed="$cacheDir/api/failed-lookups/$kind--$encoded"
		if [ -z "$refreshCache" ] && [ -n "$(find "$failed" -mtime -7 2>/dev/null)" ]; then
			continue # this one failed for good recently, and retrying burns quota for nothing
		fi
		status=0
		fetch "https://api.github.com/repos/php/php-src/commits?$kind=$encoded&per_page=1" "$cacheDir/api/lookups/$kind--$encoded.json" immutable || status=$?
		if [ "$status" -ne 0 ]; then
			# GitHub 500s on some of these for good, so we leave a marker and try again in a week ("overrides.json" can cover for it meanwhile)
			echo >&2 "warning: could not resolve '$kind' email '$encoded' (skipping for a week)"
			mkdir --parents "$(dirname "$failed")"
			: > "$failed"
		fi
	done <<<"$queries"

	local lookups=( "$cacheDir"/api/lookups/*.json )
	local json='{}'
	if [ "${#lookups[@]}" -gt 0 ]; then
		json="$(jq --slurp --from-file "$dir/jq/email-logins.jq" "${lookups[@]}")"
	fi
	printf '%s\n' "$json" > "$derived/email-logins.json"
}

# committer and "@php.net" emails -> GitHub logins
syncLogins() {
	local queries
	queries="$(jq --raw-output --slurpfile overrides "$overridesFile" --from-file "$dir/jq/email-queries.jq" "$derived/git-commits.json")"
	lookupEmails "$queries"
}

# php.net accounts that still have no GitHub login might have authored patches under some other address, so ask about
# the addresses whose git author name matches their people.php.net name (merge.jq does the actual name matching)
syncNameLogins() {
	local queries
	queries="$(
		jq --raw-output --library-path "$dir/jq" \
			--slurpfile emailLogins "$derived/email-logins.json" \
			--slurpfile people "$derived/people.json" \
			--slurpfile overrides "$overridesFile" \
			--from-file "$dir/jq/name-email-queries.jq" \
			"$derived/git-commits.json"
	)"
	lookupEmails "$queries"
}

# what we know about candidate GitHub accounts (profile names and php-src commit author names), from everything cached so far,
# for confirming same-handle matches in merge.jq
buildEvidence() {
	local profiles=( "$cacheDir"/api/users/*.json )
	local commits=( "$cacheDir"/api/author-logins/*.json )
	local profilesJson='[]' commitsJson='[]'
	if [ "${#profiles[@]}" -gt 0 ]; then
		profilesJson="$(jq --slurp '.' "${profiles[@]}")"
	fi
	if [ "${#commits[@]}" -gt 0 ]; then
		commitsJson="$(jq --slurp '.' "${commits[@]}")"
	fi
	printf '%s\n' "$profilesJson" > "$derived/github-profiles.json"
	printf '%s\n' "$commitsJson" > "$derived/login-commits.json"
	jq --null-input \
		--slurpfile profiles "$derived/github-profiles.json" \
		--slurpfile commits "$derived/login-commits.json" \
		--from-file "$dir/jq/handle-evidence.jq" \
		> "$derived/handle-evidence.json"
}

# fetchProfile LOGIN: caches the GitHub profile of LOGIN, and fails when there is no usable one
# (an empty file is our marker for "no such account", so we do not ask again)
fetchProfile() {
	local login="$1"
	local profile="$cacheDir/api/users/$login.json"
	local status=0
	fetch "https://api.github.com/users/$login" "$profile" immutable || status=$?
	if [ "$status" -eq 3 ]; then
		: > "$profile"
	elif [ "$status" -ne 0 ]; then
		echo >&2 "warning: could not fetch the GitHub profile of '$login' (skipping)"
		return 1
	fi
	[ -s "$profile" ]
}

# the "<username>@php.net" bridge only reaches as far back as the git window, so ask GitHub about the older commits of everyone still unmapped
# (needs a merge first, to know who that is)
syncEmailHistory() {
	local queries
	queries="$(jq --raw-output '.report.historyCandidates[] | [ "author", (.phpNetUsername + "@php.net" | @uri) ] | @tsv' "$derived/merged.json")"
	lookupEmails "$queries"
}

# for everyone still unmapped, look at the GitHub account named like their php.net username: merge.jq only accepts it when the profile name
# or a php-src commit author name equals the people.php.net name (the profile goes first because GitHub answers commit searches for
# logins that do not exist with a 500)
syncLoginEvidence() {
	local users user status
	users="$(jq --raw-output '.report.historyCandidates[].phpNetUsername | select(test("^[a-z0-9-]+$"))' "$derived/merged.json")"
	while IFS= read -r user; do
		if [ -z "$user" ]; then
			continue
		fi

		if ! fetchProfile "$user"; then
			continue
		fi

		status=0
		fetch "https://api.github.com/repos/php/php-src/commits?author=$user&per_page=5" "$cacheDir/api/author-logins/$user.json" immutable || status=$?
		if [ "$status" -ne 0 ]; then
			echo >&2 "warning: could not fetch the php-src commits of '$user' (skipping)"
		fi
	done <<<"$users"
	buildEvidence
}

# public members of the php org that no php.net username points at yet might be the people still unmapped, so fetch their profile names
# (merge.jq only accepts a member whose profile name equals the people.php.net name, and only when exactly one member does)
syncMemberProfiles() {
	local logins login
	logins="$(
		jq --raw-output '
			if (.report.historyCandidates | length) == 0 then empty else
				.people[]
				| select(.phpNetUsername == null and (.roles | index("php-org-member")))
				| .githubUsernames[]
				| select(test("^[A-Za-z0-9-]+$"))
			end
		' "$derived/merged.json"
	)"
	while IFS= read -r login; do
		if [ -z "$login" ]; then
			continue
		fi
		fetchProfile "$login" || :
	done <<<"$logins"
	buildEvidence
}

# the display name of everyone whose name did not come from an override or people.php.net can come from their GitHub profile,
# so fetch the profiles of those (needs a merge first, to know who that is)
syncDisplayProfiles() {
	local logins login
	logins="$(jq --raw-output '.report.profileCandidates[] | select(test("^[A-Za-z0-9-]+$"))' "$derived/merged.json")"
	while IFS= read -r login; do
		if [ -z "$login" ]; then
			continue
		fi
		fetchProfile "$login" || :
	done <<<"$logins"
	buildEvidence
}

# phpNetUsername -> [ GitHub owners of the Packagist packages under a vendor of that name ] and phpNetUsername -> verified GitHub login
# from the Gravatar profile of "<username>@php.net", both from everything cached so far
buildOutsideEvidence() {
	local packagistRows="$derived/packagist-owners.tsv"
	local gravatarRows="$derived/gravatar.tsv"
	: > "$packagistRows"
	: > "$gravatarRows"

	local file user
	for file in "$cacheDir"/packagist/*.json; do
		user="$(basename "$file" .json)"
		jq --raw-output --arg user "$user" '
			(.packages // {})
			| to_entries[]
			| (.value.repository // "")
			| capture("github\\.com/(?<owner>[^/]+)/")
			| [ $user, .owner ]
			| @tsv
		' "$file" >> "$packagistRows"
	done
	for file in "$cacheDir"/gravatar/*.json; do
		user="$(basename "$file" .json)"
		jq --raw-output --arg user "$user" '
			first(
				.entry[0].accounts[]?
				| select(.shortname == "github")
				| .url
				| capture("github\\.com/(?<login>[^/?#]+)")
				| [ $user, .login ]
				| @tsv
			)
		' "$file" >> "$gravatarRows"
	done

	jq --raw-input --null-input '
		[ inputs | split("\t") ]
		| group_by(.[0])
		| map({ key: .[0][0], value: (map(.[1]) | unique) })
		| from_entries
	' "$packagistRows" > "$derived/packagist-owners.json"
	jq --raw-input --null-input '
		[ inputs | split("\t") | { key: .[0], value: .[1] } ]
		| from_entries
	' "$gravatarRows" > "$derived/gravatar.json"
}

# two more places that can vouch for an account, for everyone still unmapped (needs a merge first, to know who that is):
# - Packagist: the owner of the packages under a vendor named like the php.net username is only a candidate, merge.jq wants the profile name to equal the people.php.net name
# - Gravatar: the profile of the md5 of "<username>@php.net" sometimes lists verified accounts, including GitHub
syncOutsideEvidence() {
	local users user hash status
	users="$(jq --raw-output '.report.unmappedUsers[] | select(test("^[a-z0-9._-]+$"))' "$derived/merged.json")"
	while IFS= read -r user; do
		if [ -z "$user" ]; then
			continue
		fi

		status=0
		fetch "https://packagist.org/packages/list.json?vendor=$user&fields%5B%5D=repository" "$cacheDir/packagist/$user.json" immutable || status=$?
		if [ "$status" -ne 0 ]; then
			echo >&2 "warning: could not list the Packagist packages of vendor '$user' (skipping)"
		fi

		hash="$(printf '%s' "$user@php.net" | md5sum | cut --delimiter=' ' --fields=1)"
		status=0
		fetch "https://gravatar.com/$hash.json" "$cacheDir/gravatar/$user.json" immutable || status=$?
		if [ "$status" -eq 3 ]; then
			: > "$cacheDir/gravatar/$user.json" # no profile (an empty file is our marker, so we do not ask again)
		elif [ "$status" -ne 0 ]; then
			echo >&2 "warning: could not fetch the Gravatar profile of '$user@php.net' (skipping)"
		fi
	done <<<"$users"
	buildOutsideEvidence

	# the Packagist owners are candidates, so we need their GitHub profile names to judge them
	local owners owner profile
	owners="$(jq --raw-output '[ .[][] ] | unique[] | select(test("^[A-Za-z0-9-]+$"))' "$derived/packagist-owners.json")"
	while IFS= read -r owner; do
		if [ -z "$owner" ]; then
			continue
		fi
		profile="$cacheDir/api/users/$owner.json"
		status=0
		fetch "https://api.github.com/users/$owner" "$profile" immutable || status=$?
		if [ "$status" -eq 3 ]; then
			: > "$profile"
		elif [ "$status" -ne 0 ]; then
			echo >&2 "warning: could not fetch the GitHub profile of '$owner' (skipping)"
		fi
	done <<<"$owners"
	buildEvidence
}

syncOrg() {
	fetchPages https://api.github.com/orgs/php/public_members "$cacheDir/api/public-members"
	jq --slurp 'add // [] | map(.login)' "${pageFiles[@]}" > "$derived/org-members.json"

	fetchPages https://api.github.com/repos/php/php-src/contributors "$cacheDir/api/contributors"
	jq --slurp 'add // [] | map({ login, contributions })' "${pageFiles[@]}" > "$derived/contributors.json"
}

syncExtensions() {
	fetch https://raw.githubusercontent.com/php/php-src/master/EXTENSIONS "$cacheDir/raw/EXTENSIONS"
	jq --raw-input --slurp --from-file "$dir/jq/extensions.jq" "$cacheDir/raw/EXTENSIONS" > "$derived/extensions.json"
}

# the RFC index has no validators, so it is refetched every run; closed RFC pages never change again, so those are fetched once
syncRfcs() {
	fetch https://wiki.php.net/rfc "$cacheDir/wiki/rfc-index.html" always

	local votes="$derived/rfc-votes.ndjson"
	: > "$votes"

	local candidates slug encoded status
	candidates="$(jq --raw-input --slurp --raw-output --arg lowerBound "$rfcLowerBound" --from-file "$dir/jq/rfc-index.jq" "$cacheDir/wiki/rfc-index.html")"
	while IFS=$'\t' read -r slug encoded; do
		if [ -z "$slug" ]; then
			continue
		fi
		status=0
		fetch "https://wiki.php.net/rfc/$slug" "$cacheDir/wiki/rfc/$encoded.html" immutable || status=$?
		if [ "$status" -eq 3 ]; then
			echo >&2 "warning: RFC '$slug' is listed in the index but does not exist (skipping)"
			continue
		elif [ "$status" -ne 0 ]; then
			exit 1
		fi
		jq --raw-input --slurp --compact-output --arg slug "$slug" --from-file "$dir/jq/rfc-votes.jq" "$cacheDir/wiki/rfc/$encoded.html" >> "$votes"
	done <<<"$candidates"

	jq --slurp '.' "$votes" > "$derived/rfc-votes.json"

	local empty
	empty="$(jq --raw-output 'map(select(.voters | length == 0) | .slug) | join(" ")' "$derived/rfc-votes.json")"
	if [ -n "$empty" ]; then
		echo >&2 "warning: no votes found on these RFC pages (no vote table, or a layout we do not parse): $empty"
	fi
}

# display names are what lets us match php.net accounts to GitHub accounts when no commit email links them
syncPeople() {
	local users
	users="$(
		jq --null-input --raw-output --arg since "$rfcSince" \
			--slurpfile rfcVotes "$derived/rfc-votes.json" \
			--slurpfile extensions "$derived/extensions.json" \
			--slurpfile gitCommits "$derived/git-commits.json" \
			--slurpfile overrides "$overridesFile" \
			--from-file "$dir/jq/php-net-users.jq"
	)"

	local rows="$derived/people.tsv"
	: > "$rows"

	local user status page
	while IFS= read -r user; do
		if [ -z "$user" ]; then
			continue
		fi
		page="$cacheDir/people/$user.html"
		status=0
		fetch "https://people.php.net/$user" "$page" immutable || status=$?
		if [ "$status" -eq 3 ]; then
			: > "$page" # an empty page is our "no such user" marker
		elif [ "$status" -ne 0 ]; then
			exit 1
		fi
		jq --raw-input --slurp --raw-output --arg user "$user" --from-file "$dir/jq/people-name.jq" "$page" >> "$rows"
	done <<<"$users"

	jq --raw-input --null-input '
		[
			inputs
			| split("\t")
			| { key: .[0], value: (.[1] | if . == null or . == "" then null end) }
		]
		| from_entries
	' "$rows" > "$derived/people.json"
}

merge() {
	jq --null-input --library-path "$dir/jq" --arg since "$rfcSince" --arg generatedAt "$generatedAt" \
		--slurpfile gitCommits "$derived/git-commits.json" \
		--slurpfile emailLogins "$derived/email-logins.json" \
		--slurpfile orgMembers "$derived/org-members.json" \
		--slurpfile contributors "$derived/contributors.json" \
		--slurpfile extensions "$derived/extensions.json" \
		--slurpfile rfcVotes "$derived/rfc-votes.json" \
		--slurpfile people "$derived/people.json" \
		--slurpfile evidence "$derived/handle-evidence.json" \
		--slurpfile profiles "$derived/github-profiles.json" \
		--slurpfile packagist "$derived/packagist-owners.json" \
		--slurpfile gravatar "$derived/gravatar.json" \
		--slurpfile overrides "$overridesFile" \
		--from-file "$dir/jq/merge.jq" \
		> "$derived/merged.json"
}

# the dataset and its report go to the output directory (so they can be tracked together there), and an existing dataset
# is left alone when nothing but "generatedAt" would change (so a repo of the output stays clean on no-op runs)
outputStatus=''
writeOutput() {
	local report new
	report="$(dirname "$output")/resolution-report.json"
	new="$output.new"

	jq --tab \
		--arg commitsPinned "$commitsSincePinned" \
		--arg rfcPinned "$rfcSincePinned" \
		--arg commitsDate "$sinceDate" \
		--arg rfcDate "$rfcSince" \
		'
			.report
			+ {
				parameters: {
					commitsSince: (if $commitsPinned == "" then null else $commitsPinned end),
					rfcSince: (if $rfcPinned == "" then null else $rfcPinned end),
					windows: { commitsSince: $commitsDate, rfcSince: $rfcDate },
				},
			}
		' "$derived/merged.json" > "$report"
	jq --sort-keys --tab 'del(.report)' "$derived/merged.json" > "$new"

	if [ -s "$output" ] && jq --null-input --exit-status \
		--slurpfile old "$output" \
		--slurpfile new "$new" \
		'($old[0] | del(.generatedAt)) == ($new[0] | del(.generatedAt))' > /dev/null 2>&1
	then
		rm "$new"
		outputStatus='unchanged (only generatedAt would differ):'
	else
		mv "$new" "$output"
		outputStatus='wrote'
	fi
}

primeGithubLimit
syncPhpSrc
syncExtensions
syncRfcs
syncOrg
syncPeople
syncLogins # these two are last, because without a token they spend most of their time sleeping
syncNameLogins

# merging is cheap, so each round of evidence gathering is preceded by a merge that tells us who still needs it (and followed by one that uses it)
buildEvidence
buildOutsideEvidence
merge
syncEmailHistory
merge
syncLoginEvidence
merge
syncMemberProfiles
merge
syncOutsideEvidence
merge
syncDisplayProfiles
merge

writeOutput

jq --raw-output '.report.multiplePhpNetUsernames[] | "warning: one person has several php.net usernames, only the first is in the dataset: \(join(" "))"' "$derived/merged.json" >&2
jq --raw-output --arg status "$outputStatus" '"\($status) \(input_filename): \(.people | length) people, \(.people | map(select(.githubUsernames | length == 0)) | length) without a GitHub account"' "$output"

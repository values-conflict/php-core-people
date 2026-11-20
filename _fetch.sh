#!/usr/bin/env bash
set -Eeuo pipefail

# polite, cacheable HTTP fetching (sourced by sync-authorities.sh)
#
# the caller must define these before calling anything here:
# - refreshCache: non-empty to ignore every cached copy
# - minInterval: minimum seconds between any two requests (to any host)
# - rateReserve: GitHub API requests to leave unspent (we sleep until the limit resets instead of dipping below it)

lastRequest=0
rateLimit=''
rateRemaining=''
rateReset=''

# fetchPages stops after this many pages no matter what (a runaway "Link" loop is not a thing we want to debug)
maxPages=50

paceRequests() {
	local wait=$(( lastRequest + minInterval - EPOCHSECONDS ))
	if [ "$wait" -gt 0 ]; then
		sleep "$wait"
	fi
	lastRequest="$EPOCHSECONDS"
}

githubWaitForQuota() {
	if [ -z "$rateRemaining" ] || [ "$rateRemaining" -gt "$rateReserve" ]; then
		return 0
	fi
	local wait=$(( rateReset - EPOCHSECONDS + 1 ))
	if [ "$wait" -gt 0 ]; then
		echo >&2 "info: $rateRemaining GitHub API requests remaining (reserve: $rateReserve); sleeping ${wait}s until the limit resets"
		sleep "$wait"
	fi
	rateRemaining=''
}

# fetch URL DEST [MODE]
# - "immutable" never re-requests an existing DEST (unless refreshCache is set)
# - "revalidate" (default) re-requests with If-None-Match when we saved an ETag last time
# - "always" re-requests unconditionally
# returns 0 on success, 3 on a 404, and 4 on any other failure (DEST is left alone in both cases)
# - callers that cannot do without the page just call fetch plainly, so "set -e" ends the run
# - callers that can cope (see syncLogins) check the status
fetch() {
	local url="$1"; shift
	local dest="$1"; shift
	local mode="${1:-revalidate}"

	if [ -z "$refreshCache" ] && [ "$mode" = 'immutable' ] && [ -e "$dest" ]; then
		return 0
	fi

	mkdir --parents "$(dirname "$dest")"

	local tmp="$dest.tmp"
	local args=(
		--fail --silent --show-error --location
		--max-time 300
		--output "$tmp"
		--write-out '%{http_code}\n%header{etag}\n%header{x-ratelimit-remaining}\n%header{x-ratelimit-reset}\n%header{retry-after}\n%header{x-ratelimit-limit}\n'
	)

	local isGithubApi=
	case "$url" in
		https://api.github.com/*)
			isGithubApi=1
			args+=(
				--header 'Accept: application/vnd.github+json'
				--header 'X-GitHub-Api-Version: 2022-11-28'
			)
			if [ -n "${GITHUB_TOKEN:-}" ]; then
				# curl reads the token from its own environment, so it never shows up in "ps" or in xtrace
				args+=( --variable '%GITHUB_TOKEN' --expand-header 'Authorization: Bearer {{GITHUB_TOKEN}}' )
			fi
			;;
	esac

	if [ -z "$refreshCache" ] && [ "$mode" = 'revalidate' ] && [ -e "$dest" ] && [ -s "$dest.etag" ]; then
		args+=( --header "If-None-Match: $(< "$dest.etag")" )
	fi

	local attempt=0 maxAttempts=5
	while true; do
		attempt=$(( attempt + 1 ))

		if [ -n "$isGithubApi" ]; then
			githubWaitForQuota
		fi
		paceRequests

		echo >&2 "fetch: $url"
		local out status=0
		out="$(curl "${args[@]}" "$url")" || status=$?

		local meta
		readarray -t meta <<<"$out"
		local code="${meta[0]:-000}" etag="${meta[1]:-}" remaining="${meta[2]:-}" reset="${meta[3]:-}" retryAfter="${meta[4]:-}" limit="${meta[5]:-}"
		case "$retryAfter" in *[!0-9]*) retryAfter= ;; esac # we only understand the "seconds" form

		if [ -n "$isGithubApi" ] && [ -n "$remaining" ]; then
			rateLimit="$limit"
			rateRemaining="$remaining"
			rateReset="$reset"
		fi

		if [ "$status" -eq 0 ]; then
			if [ "$code" = '304' ]; then
				rm --force "$tmp"
			else
				mv "$tmp" "$dest"
				if [ -n "$etag" ]; then
					printf '%s\n' "$etag" > "$dest.etag"
				else
					rm --force "$dest.etag"
				fi
			fi
			return 0
		fi

		rm --force "$tmp"

		local delay=$(( attempt * 10 ))
		case "$code" in
			404) return 3 ;;

			403 | 429)
				if [ -n "$retryAfter" ]; then
					delay="$retryAfter"
				elif [ "$remaining" = '0' ] && [ -n "$reset" ]; then
					delay=$(( reset - EPOCHSECONDS + 1 ))
				else
					delay=$(( attempt * 60 )) # secondary rate limits (or a bad token) do not say how long to wait
				fi
				;;

			4*)
				echo >&2 "error: '$url' returned HTTP $code"
				return 4
				;;
		esac

		if [ "$attempt" -ge "$maxAttempts" ]; then
			echo >&2 "error: giving up on '$url' after $attempt attempts (last status: curl $status, HTTP $code)"
			return 4
		fi
		if [ "$delay" -lt 1 ]; then
			delay=1
		fi
		echo >&2 "warning: '$url' failed (curl $status, HTTP $code); retrying in ${delay}s"
		sleep "$delay"
	done
}

# fetchPages URL DESTPREFIX
# - URL has no query string; we add "per_page=100&page=N" ourselves
# - fills the "pageFiles" array with the DESTPREFIX.N.json files that make up the whole listing
pageFiles=()
fetchPages() {
	local url="$1"; shift
	local prefix="$1"; shift

	pageFiles=()
	local page=1 dest count
	while [ "$page" -le "$maxPages" ]; do
		dest="$prefix.$page.json"
		fetch "$url?per_page=100&page=$page" "$dest"
		pageFiles+=( "$dest" )
		count="$(jq 'length' "$dest")"
		if [ "$count" -lt 100 ]; then
			break
		fi
		page=$(( page + 1 ))
	done
}

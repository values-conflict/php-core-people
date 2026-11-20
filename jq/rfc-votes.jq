# extracts who voted on a wiki.php.net RFC page
# - input: the RFC page as one string (--raw-input --slurp), --arg slug
# - votes live in DokuWiki "doodle" tables: one "data_row" per voter, with the voter's people.php.net link in the first cell and a success.png marker (titled with the vote timestamp) in whichever Yes/No/Abstain cell they picked
# - output: { slug, voters: { phpNetUsername: "YYYY-MM-DD" | null } } where the date is the voter's latest vote
# - the wiki prints those timestamps without a timezone, so we keep the date as shown (which can put a vote a day off at the edge of the window)
def strip_tags:
	gsub("<[^>]*>"; "")
	| gsub("&nbsp;"; " ")
	| gsub("^\\s+|\\s+$"; "")
;

[
	match("<table class=\"doodle__results\">[\\s\\S]*?</table>"; "g").string
	| match("<tr class=\"data_row\"[^>]*>[\\s\\S]*?</tr>"; "g").string
	| capture("<td class=\"data_caption\"[^>]*>(?<caption>[\\s\\S]*?)</td>(?<cells>[\\s\\S]*)") as { $caption, $cells }
	| [
		$cells
		| match("<td class=\"data_data\"[^>]*>(?<cell>[\\s\\S]*?)</td>"; "g").captures[0].string
		| select(test("success\\.png"))
	] as $votes
	| select($votes | length > 0)
	| {
		user: (
			(
				$caption
				| capture("people\\.php\\.net/(?<user>[^\"/?#]+)").user
			) // ($caption | strip_tags)
			| ascii_downcase
		),
		date: (
			[
				$votes[]
				| capture("title=\"(?<year>[0-9]{4})/(?<month>[0-9]{2})/(?<day>[0-9]{2})")
				| "\(.year)-\(.month)-\(.day)"
			]
			| max
		),
	}
	| select(.user != "")
]
| {
	slug: $slug,
	voters: (
		group_by(.user)
		| map({ key: .[0].user, value: ([ .[].date ] | max) })
		| from_entries
	),
}

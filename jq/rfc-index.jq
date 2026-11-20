# lists the closed RFCs on the wiki.php.net RFC index that are recent enough to be worth fetching, as "slug<tab>url-encoded-slug" lines
# - input: the index page as one string (--raw-input --slurp)
# - --arg lowerBound: skip RFCs whose newest date in the index text is older than this (YYYY-MM-DD)
# - "closed" means the index files it under "Accepted", "Implemented", or "Declined" (not "In voting phase", "Under Discussion", etc)
# - the index annotations are free-form ("Created 2026-03-02, Voting started: ...") so we only trust them for this coarse prefilter (the actual vote timestamps come from the RFC pages)
foreach (
	match("<h(?<level>[23]) class=\"sectionedit[0-9]+\" id=\"(?<heading>[^\"]+)\">|<li class=\"level1\"><div class=\"li\"> <a href=\"/rfc/(?<slug>[^\"]+)\"[^>]*>(?<title>[^<]*)</a>(?<meta>[^\n]*?)</div>"; "g")
	| .captures
	| map(select(.name != null and .string != null) | { key: .name, value: .string })
	| from_entries
) as $m (
	{};
	if $m.heading then
		if $m.level == "2" then
			.section = $m.heading
		end
		| .entry = null
	else
		.entry = $m
	end;
	if .entry then
		{
			slug: .entry.slug,
			section,
			newest: ([ .entry.meta | scan("[0-9]{4}-[0-9]{2}-[0-9]{2}") ] | max),
		}
	else empty end
)
| select(.section | IN("accepted", "implemented", "declined"))
| select(.newest != null and .newest >= $lowerBound)
| [ .slug, (.slug | @uri) ]
| @tsv

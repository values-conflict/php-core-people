# turns "git log" lines into commit objects
# input: --raw-input --null-input, with lines of "%H<tab>%ae<tab>%an<tab>%as<tab>%ce<tab>%cn<tab>%cs"
[
	inputs
	| select(length > 0)
	| split("\t")
	| {
		sha: .[0],
		authorEmail: (.[1] | ascii_downcase),
		authorName: .[2],
		authorDate: .[3],
		committerEmail: (.[4] | ascii_downcase),
		committerName: .[5],
		committerDate: .[6],
	}
]

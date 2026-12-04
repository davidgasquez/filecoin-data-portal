check:
	bin/ruff check fdp assets
	bin/ruff format --check fdp assets
	bin/ty check fdp assets
	bin/fdp check

qmd:
	qmd update
	qmd embed --chunk-strategy auto

.PHONY: test lint help

help:
	@printf "Available targets:\n"
	@printf "  make test   Run PSScriptAnalyzer lint then Pester tests\n"
	@printf "  make lint   Lint every PowerShell script and test file\n"
	@printf "  make help   Show this help\n"

lint:
	pwsh -NoProfile -File ./run-lint.ps1

test:
	pwsh -NoProfile -File ./run-tests.ps1

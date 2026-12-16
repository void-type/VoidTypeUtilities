# Tab completion for branch names after git subcommands that take one (switch/checkout/branch/merge/rebase),
# including the short git aliases configured via: git config --global alias.sw switch / alias.ck checkout / alias.br branch
$global:gitBranchArgSubcommands = @{
  switch   = 'switch'
  checkout = 'checkout'
  branch   = 'branch'
  merge    = 'merge'
  rebase   = 'rebase'
}

Register-ArgumentCompleter -Native -CommandName git -ScriptBlock {
  param($wordToComplete, $commandAst, $cursorPosition)

  $tokens = $commandAst.CommandElements | ForEach-Object { $_.Extent.Text }

  if ($tokens.Count -gt 1 -and $global:gitBranchArgSubcommands.ContainsKey($tokens[1])) {
    git branch --format '%(refname:short)' 2>$null |
      Where-Object { $_ -like "$wordToComplete*" } |
      Sort-Object |
      ForEach-Object {
        [System.Management.Automation.CompletionResult]::new($_, $_, 'ParameterValue', $_)
      }
  } else {
    # Fall back to normal file completion for everything else (git add, git log <path>, etc.)
    [System.Management.Automation.CompletionCompleters]::CompleteFilename($wordToComplete)
  }
}

function Search-GitRepo {
  <#
      .SYNOPSIS
      Search Git history for strings.

      .DESCRIPTION
      Uses git grep to find strings in files checked into git.

      .EXAMPLE
      Search-GitRepo -SearchText "myPassword1", "somethingSecret"

      .EXAMPLE
      $secretsArray | Search-GitRepo
      #>
  [CmdletBinding()]param(
    [Parameter(Mandatory = $true, Position = 1, ValueFromPipeline = $true)]
    [string[]]$SearchText
  )

  process {
    $SearchText | ForEach-Object {
      Write-Verbose "Searching $_"
      git grep "$_" $(git rev-list --reverse --all) | Write-Output
    }
  }
}

function Get-GitCommitFileNames {
  <#
      .SYNOPSIS
      List the names of files that were changed in a specific git commit or commit range (eg: 80f94e0~1..f707969)
      #>
  [CmdletBinding()]
  param (
    [Parameter(Mandatory = $true)]
    [string]$CommitId,
    [switch]$Deleted
  )

  $filter = if ($Deleted) { 'D' } else { 'ACMRT' }

  return git diff-tree -r --no-commit-id --name-only --diff-filter=$filter $CommitId
}

function Copy-GitCommitFiles {
  <#
      .SYNOPSIS
      Copy files (the current state of them) that were changed in a specific git commit or commit range (eg: 80f94e0~1..f707969)
      #>
  [CmdletBinding()]
  param (
    [Parameter(Mandatory = $true)]
    [string]$CommitId,
    [string]$OutputDirectory = '~/Downloads/CommitCopy-{CommitId}'
  )

  $OutputDirectory = $OutputDirectory -replace '{CommitId}', $CommitId

  [string[]]$changedFiles = Get-GitCommitFileNames $CommitId

  $changedFiles |
    ForEach-Object {
      New-Item -ItemType File -Path "$OutputDirectory/$_" -Force
      Copy-Item $_ -Destination "$OutputDirectory/$_"
    }
}

function Remove-GitOldBranches {
  <#
      .SYNOPSIS
      Quick prune of git repo branches (remote cache and local)
      #>
  [CmdletBinding()]
  param (
    [Parameter()]
    [string[]]
    $OtherBranchesToIgnore
  )

  git fetch --prune

  git branch --merged |
    ForEach-Object { $_.Trim() } |
    # Doesn't start with * (current branch)
    Where-Object { $_ -notmatch '^\*' } |
    # Don't remove typical trunk branches
    Where-Object { $_ -notin 'main', 'master', 'dev', 'develop' } |
    # Don't remove specified branches
    Where-Object { $_ -notin $OtherBranchesToIgnore } |
    # Delete merged branch
    ForEach-Object { git branch -d $_ }

  # The following branches' upstream has been removed
  $staleBranches = git branch -vv | Where-Object { $_ -match '\[.*: gone\]' } | ForEach-Object { ($_ -split '\s+')[1] }

  # if there are any stale branch prompt to delete them
  if ($staleBranches.Count -eq 0) {
    return
  }

  Write-Host "The following branches have 'gone' upstream, but we cannot tell if they've been merged:" -ForegroundColor Yellow
  $staleBranches | ForEach-Object { Write-Host "  $_" -ForegroundColor Yellow }

  $confirmation = Read-Host "Do you want to delete these branches? (y/n)"
  if ($confirmation -eq 'y') {
    foreach ($branch in $staleBranches) {
      git branch -D $branch
    }
    return
  }
}

function Get-GitDefaultBranch {
  <#
      .SYNOPSIS
      Get the remote's default branch (origin/HEAD). Falls back to main, then dev.

      .DESCRIPTION
      If origin/HEAD is unset (repo wasn't cloned), asks the remote and caches the answer.
      #>
  [CmdletBinding()]
  param ()

  $ref = git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>$null

  if (-not $ref) {
    git remote set-head origin --auto 2>&1 | Out-Null
    $ref = git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>$null
  }

  if ($ref) {
    return $ref -replace '^origin/', ''
  }

  foreach ($candidate in 'main', 'dev') {
    git show-ref --quiet "refs/remotes/origin/$candidate" "refs/heads/$candidate"
    if ($LASTEXITCODE -eq 0) {
      return $candidate
    }
  }
}

function Sync-GitDefaultBranch {
  <#
      .SYNOPSIS
      Switch to the default branch, pull, and prune old branches. Use before starting new work.

      .DESCRIPTION
      Stops if tracked files have uncommitted changes.

      .EXAMPLE
      Sync-GitDefaultBranch

      .EXAMPLE
      Sync-GitDefaultBranch -Branch dev
      #>
  [CmdletBinding()]
  param (
    [Parameter()]
    [string]
    $Branch
  )

  if (git status --porcelain --untracked-files=no) {
    Write-Error 'Uncommitted changes. Commit or stash them first.'
    return
  }

  if (-not $Branch) {
    $Branch = Get-GitDefaultBranch
  }

  if (-not $Branch) {
    Write-Error 'Could not find a default branch. Pass -Branch.'
    return
  }

  git switch $Branch
  if ($LASTEXITCODE -ne 0) {
    return
  }

  git pull
  if ($LASTEXITCODE -ne 0) {
    return
  }

  Remove-GitOldBranches
}

function Show-GitStatuses {
  cdd

  Invoke-ChildDirectories {
    $currentDirectory = Get-Location | Get-Item | Select-Object -ExpandProperty Name

    $gitStatus = git status --porcelain 2>$null

    if ($gitStatus) {
      # Count different types of changes
      $added = ($gitStatus | Where-Object { $_ -match '^A' }).Count
      $modified = ($gitStatus | Where-Object { $_ -match '^M' }).Count
      $deleted = ($gitStatus | Where-Object { $_ -match '^D' }).Count
      $renamed = ($gitStatus | Where-Object { $_ -match '^R' }).Count
      $untracked = ($gitStatus | Where-Object { $_ -match '^\?\?' }).Count
      # $staged = ($gitStatus | Where-Object { $_ -match '^[AMDRC]' }).Count
      # $unstaged = ($gitStatus | Where-Object { $_ -match '^.[MD]' }).Count

      # Get ahead/behind info
      $aheadBehind = git rev-list --left-right --count HEAD...@ { u } 2>$null
      if ($aheadBehind) {
        $ahead = ($aheadBehind -split '\s+')[0]
        $behind = ($aheadBehind -split '\s+')[1]
      } else {
        $ahead = 0
        $behind = 0
      }

      # Build summary string with colors
      $summary = @()
      if ($behind -gt 0) { $summary += "↓$behind" }
      if ($ahead -gt 0) { $summary += "↑$ahead" }
      if ($added -gt 0) { $summary += @{ Text = 'A'; Number = $added; Color = 'Green' } }
      if ($modified -gt 0) { $summary += @{ Text = 'M'; Number = $modified; Color = 'Yellow' } }
      if ($deleted -gt 0) { $summary += @{ Text = 'D'; Number = $deleted; Color = 'Red' } }
      if ($renamed -gt 0) { $summary += @{ Text = 'R'; Number = $renamed; Color = 'Cyan' } }
      if ($untracked -gt 0) { $summary += @{ Text = 'U'; Number = $untracked; Color = 'Green' } }

      if ($summary.Count -gt 0) {
        Write-Host "$currentDirectory " -NoNewline
        Write-Host ' [' -NoNewline -ForegroundColor Gray

        $isFirst = $true
        foreach ($item in $summary) {
          if (-not $isFirst) { Write-Host ' ' -NoNewline }

          if ($item -is [hashtable]) {
            Write-Host $item.Number -NoNewline
            Write-Host $item.Text -NoNewline -ForegroundColor $item.Color
          } else {
            Write-Host $item -NoNewline -ForegroundColor Yellow
          }
          $isFirst = $false
        }

        Write-Host ']' -ForegroundColor Gray
      }
    }
  }

  Pop-Location
}

function Edit-GitConfig {
  & $global:vtuDefaultIde "$env:USERPROFILE\.gitconfig"
}

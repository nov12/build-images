#!/usr/bin/env python3
"""Resolve an official GitHub release without relying on package registry tags."""

import argparse
import json
import re
import subprocess


def precedence(version):
    """SemVer precedence: alpha < rc < stable, numeric identifiers compare as numbers."""
    core, _, prerelease = version.partition('-')
    identifiers = tuple(
        (0, int(item), '') if item.isdigit() else (1, 0, item)
        for item in prerelease.split('.')
    )
    return tuple(map(int, core.split('.'))), not prerelease, identifiers


def select_release(releases, tag_prefix='v', include_prereleases=False, channel=None):
    pattern = re.compile(re.escape(tag_prefix) + r'[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?')
    candidates = [
        release for release in releases
        if release.get('draft') is False
        and (include_prereleases or release.get('prerelease') is False)
        and release.get('published_at')
        and pattern.fullmatch(release.get('tag_name', ''))
        and (channel is None or release['tag_name'][len(tag_prefix):].partition('-')[2].split('.')[0] == channel)
    ]
    if not candidates:
        raise ValueError('No published release matches the requested tag prefix and release policy')
    # Release lines overlap: 0.2.1-rc.5 was published after 0.2.2-alpha.2. Neither
    # publication nor creation time may move a tag back to an older version.
    return max(candidates, key=lambda release: precedence(release['tag_name'][len(tag_prefix):]))


def resolve_release(repository, tag_prefix='v', include_prereleases=False, channel=None):
    if not re.fullmatch(r'[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+', repository):
        raise ValueError('Expected a GitHub owner/repository')
    include_prereleases = include_prereleases or channel is not None
    endpoint = f'repos/{repository}/releases'
    if include_prereleases:
        command = ['gh', 'api', '--paginate', '--slurp', endpoint + '?per_page=100']
    else:
        command = ['gh', 'api', endpoint + '/latest']
    response = json.loads(subprocess.run(command, check=True, capture_output=True, text=True).stdout)
    releases = [release for page in response for release in page] if include_prereleases else [response]
    return select_release(releases, tag_prefix, include_prereleases, channel)['tag_name']


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('repository')
    parser.add_argument('--tag-prefix', default='v')
    parser.add_argument('--include-prereleases', action='store_true')
    parser.add_argument('--channel', help='Only match prereleases of this channel, e.g. rc for X.Y.Z-rc.N')
    args = parser.parse_args()
    try:
        print(resolve_release(args.repository, args.tag_prefix, args.include_prereleases, args.channel))
    except (ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f'Release resolution failed: {error}\n')


if __name__ == '__main__':
    main()

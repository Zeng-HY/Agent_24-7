from types import SimpleNamespace

import pytest

import console_layout


class Chats:
    def __init__(self, paths):
        self.paths = [str(p) for p in paths]
        self.asked = []

    def folders(self, app=''):
        self.asked.append(app)
        return [{'path': p} for p in self.paths]


def agent(projectless=False, own_only=False):
    return SimpleNamespace(can=lambda what: projectless and what == 'new_projectless',
                           new_folder_list_own_only=own_only)


def test_match_folder(tmp_path):
    work = tmp_path / 'work'
    lanes = work / 'lanes'
    lane = lanes / 'one'
    other = tmp_path / 'other'
    for p in (lane, other):
        p.mkdir(parents=True)
    chats = Chats([other, work, lanes])
    assert console_layout.match_folder(chats, 'codex', agent(), str(work)) == (str(work), False)
    assert console_layout.match_folder(chats, 'codex', agent(), str(lane)) == (str(lanes), False)
    assert console_layout.match_folder(chats, 'codex', agent(True), str(tmp_path / 'elsewhere')) == ('', True)
    assert console_layout.match_folder(chats, 'codex', agent(), '') == (str(other), False)
    own = Chats([])
    with pytest.raises(ValueError, match='未找到可用于 deepseek 的工作目录'):
        console_layout.match_folder(own, 'deepseek', agent(own_only=True), str(work))
    assert own.asked == ['deepseek'] and chats.asked == ['', '', '', '']

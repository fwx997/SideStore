"""Validate resource syntax, unique keys and substitution contracts for Chinese UI."""
from collections import Counter
import json
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]
ENTRY = re.compile(r'^"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)";', re.M)
PLACEHOLDER = re.compile(r'%(?!%)(?:(\d+)\$)?(?:[-+0#]*\d*(?:\.\d+)?)?((?:ll|l)?[diuf@])')


def substitutions(text):
    text = text.replace('%%', '')
    return Counter((int(index) if index else offset, kind)
                   for offset, (index, kind) in enumerate(PLACEHOLDER.findall(text), 1))


class ChineseCatalogTests(unittest.TestCase):
    def test_resources_preserve_format_arguments(self):
        paths = [ROOT / area / 'zh-Hans.lproj/Localizable.strings'
                 for area in ('AltStore', 'AltWidget', 'SideBackup')]
        for path in paths:
            contents = path.read_text(encoding='utf8')
            entries = [(json.loads('"'+key+'"'), json.loads('"'+value+'"'))
                       for key, value in ENTRY.findall(contents)]
            self.assertTrue(entries, path)
            counts = Counter(key for key,value in entries)
            duplicates = [key for key,count in counts.items() if count > 1]
            self.assertEqual(duplicates, [], str(path))
            for key,value in entries:
                with self.subTest(path=path.name,key=key):
                    self.assertEqual(substitutions(key), substitutions(value))


if __name__ == '__main__': unittest.main()

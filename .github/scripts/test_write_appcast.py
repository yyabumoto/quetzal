import unittest
import xml.etree.ElementTree as ET

from write_appcast import SPARKLE, appcast


def read(notes):
    return ET.fromstring(appcast(version="0.1.2", build="345", minimum_system_version="26.0",
                                 url="https://example.com/Quetzal-0.1.2.dmg", length=1234, signature="c2ln+/==",
                                 notes=notes))


class AppcastTests(unittest.TestCase):
    def assert_notes(self, notes, expected):
        root = read(notes)
        self.assertEqual(root.findtext("channel/item/description"), expected)
        self.assertEqual(len(root.findall(".//enclosure")), 1)
        self.assertEqual(len(root.findall("channel/item/*")), 6)

    def test_describes_one_release(self):
        root = read("## What's Changed\n")
        self.assertEqual(root.tag, "rss")
        self.assertEqual(root.get("version"), "2.0")
        items = root.findall("channel/item")
        self.assertEqual(len(items), 1)
        item = items[0]
        self.assertEqual(item.findtext("title"), "0.1.2")
        self.assertEqual(item.findtext(f"{{{SPARKLE}}}version"), "345")
        self.assertEqual(item.findtext(f"{{{SPARKLE}}}shortVersionString"), "0.1.2")
        self.assertEqual(item.findtext(f"{{{SPARKLE}}}minimumSystemVersion"), "26.0")
        self.assertEqual(item.find("description").get(f"{{{SPARKLE}}}format"), "markdown")
        self.assertEqual(item.findtext("description"), "## What's Changed\n")
        self.assertEqual(item.find("enclosure").attrib, {
            "url": "https://example.com/Quetzal-0.1.2.dmg", "length": "1234", "type": "application/octet-stream",
            f"{{{SPARKLE}}}edSignature": "c2ln+/=="})

    def test_keeps_markup_in_notes_as_text(self):
        notes = "a ]]> <b> & &amp; \"x\" 'y' </description><enclosure url=\"https://example.com/other.dmg\"/>\n"
        self.assert_notes(notes, notes)

    def test_removes_characters_that_xml_cannot_contain(self):
        self.assert_notes("a\x00\x08\x0b\x1b\ufffe\uffffb\tc\n", "ab\tc\n")

    def test_keeps_other_scripts_and_emoji(self):
        notes = "更新を確認する 🎉\n"
        self.assert_notes(notes, notes)

    def test_accepts_empty_notes(self):
        self.assert_notes("", "")


if __name__ == "__main__":
    unittest.main()

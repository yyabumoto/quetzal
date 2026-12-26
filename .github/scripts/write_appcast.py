"""Writes the Sparkle appcast for one release to standard output."""
import argparse
import re
import sys
import xml.etree.ElementTree as ET

SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
# Characters that XML 1.0 can't contain, even escaped.
INVALID = re.compile("[^\t\n\r\u0020-\uD7FF\uE000-\uFFFD\U00010000-\U0010FFFF]")


def appcast(version, build, minimum_system_version, url, length, signature, notes):
    ET.register_namespace("sparkle", SPARKLE)
    rss = ET.Element("rss", version="2.0")
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = "Quetzal"
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = version
    ET.SubElement(item, f"{{{SPARKLE}}}version").text = build
    ET.SubElement(item, f"{{{SPARKLE}}}shortVersionString").text = version
    ET.SubElement(item, f"{{{SPARKLE}}}minimumSystemVersion").text = minimum_system_version
    ET.SubElement(item, "description", {f"{{{SPARKLE}}}format": "markdown"}).text = INVALID.sub("", notes)
    ET.SubElement(item, "enclosure", {
        "url": url, "length": str(length), "type": "application/octet-stream",
        f"{{{SPARKLE}}}edSignature": signature})
    return ET.tostring(rss, encoding="utf-8", xml_declaration=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("version", "build", "minimum-system-version", "url", "length", "signature", "notes-file"):
        parser.add_argument(f"--{name}", required=True)
    options = parser.parse_args()
    with open(options.notes_file, encoding="utf-8") as file:
        notes = file.read()
    sys.stdout.buffer.write(appcast(options.version, options.build, options.minimum_system_version, options.url,
                                    options.length, options.signature, notes))


if __name__ == "__main__":
    main()

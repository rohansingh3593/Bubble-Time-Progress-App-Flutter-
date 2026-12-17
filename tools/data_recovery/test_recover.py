import unittest
from recover import visible_nodes, PACKAGE

class RecoveryTests(unittest.TestCase):
    def test_only_old_app_text(self):
        xml = f'<hierarchy><node package="{PACKAGE}" text="task"/><node package="other" text="private"/></hierarchy>'
        self.assertEqual([n["text"] for n in visible_nodes(xml)], ["task"])

    def test_no_readable_app_nodes(self):
        with self.assertRaises(ValueError):
            visible_nodes('<hierarchy><node package="other" text="private"/></hierarchy>')

    def test_capture_rejects_document_type(self):
        with self.assertRaisesRegex(ValueError, "document type"):
            visible_nodes(b'<!DOCTYPE hierarchy><hierarchy/>')

if __name__ == "__main__":
    unittest.main()

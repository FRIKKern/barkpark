#!/usr/bin/env python3

import json
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from tempfile import TemporaryDirectory

from paper_structure import (
    audit_documents,
    canonicalize_blocks,
    main,
    write_repair_plan,
)


def text(value):
    return [{"type": "text", "value": value}]


class PaperStructureAuditTest(unittest.TestCase):
    def test_site_spawner_dialect_is_fully_path_addressed(self):
        document = {
            "_id": "site-spawner-wave-10",
            "_rev": "rev-1",
            "blocks": [
                {"type": "list", "items": [{"content": text("visible intent")}]},
                {
                    "type": "table",
                    "rows": [
                        {
                            "header": True,
                            "cells": [{"content": text("heading")}],
                        },
                        {"cells": [{"content": text("body")}]},
                    ],
                },
                {"type": "callout", "text": "stranded"},
            ],
        }

        report = audit_documents([document])

        self.assertEqual(report["papers_scanned"], 1)
        self.assertEqual(report["papers_affected"], 1)
        self.assertEqual(report["violations"], 7)
        self.assertEqual(report["safe_repair_violations"], 7)
        self.assertEqual(
            report["violation_counts"],
            {
                "callout_text_stranded": 1,
                "list_item_object_wrapper": 1,
                "table_cell_object_wrapper": 2,
                "table_row_header_marker": 1,
                "table_row_object_wrapper": 2,
            },
        )

    def test_canonical_shapes_are_clean(self):
        document = {
            "_id": "clean",
            "_rev": "rev-1",
            "blocks": [
                {"type": "list", "items": [text("item")]},
                {
                    "type": "table",
                    "head": [text("heading")],
                    "rows": [[text("body")]],
                },
                {"type": "callout", "content": text("body")},
            ],
        }

        report = audit_documents([document])
        self.assertEqual(report["violations"], 0)
        self.assertEqual(report["papers_affected"], 0)

    def test_duplicate_ids_and_appendix_numbers_are_path_addressed_in_children(self):
        document = {
            "_id": "duplicate-outline",
            "_rev": "rev-1",
            "blocks": [
                {
                    "id": "epb-evidence-appendix-1",
                    "type": "expandable",
                    "summary": "Evidence appendix 1 — first",
                    "children": [
                        {"id": "proof", "type": "paragraph", "content": text("one")}
                    ],
                },
                {
                    "id": "epb-evidence-appendix-1",
                    "type": "expandable",
                    "summary": "Evidence appendix 1 — second",
                    "children": [
                        {"id": "proof", "type": "paragraph", "content": text("two")}
                    ],
                },
            ],
        }

        report = audit_documents([document])

        self.assertEqual(
            report["violation_counts"],
            {
                "duplicate_block_id": 2,
                "evidence_appendix_number_duplicate": 1,
            },
        )
        self.assertEqual(
            [finding["path"] for finding in report["findings"]],
            [
                "blocks[1]",
                "blocks[1].children[0]",
                "blocks[1].summary",
            ],
        )

    def test_empty_paragraph_spacers_are_path_addressed_and_removed_recursively(self):
        blocks = [
            {"type": "paragraph", "content": text("visible")},
            {"type": "paragraph", "content": []},
            {
                "type": "section",
                "blocks": [
                    {"type": "paragraph", "content": []},
                    {"type": "paragraph", "content": text("nested")},
                ],
            },
        ]
        document = {"_id": "spaced", "_rev": "rev-1", "blocks": blocks}

        report = audit_documents([document])
        normalized = canonicalize_blocks(blocks)

        # #36585: every reader renders an empty paragraph as nothing, so a
        # spacer is a note, not a violation. The paths stay in `notes`.
        self.assertEqual(report["violations"], 0)
        self.assertEqual(report["violation_counts"], {})
        self.assertEqual(report["papers_affected"], 0)
        self.assertEqual(report["note_counts"], {"empty_paragraph_spacer": 2})
        self.assertEqual(report["safe_repair_notes"], 2)
        self.assertEqual(
            [note["path"] for note in report["notes"]],
            ["blocks[1]", "blocks[2].blocks[0]"],
        )
        self.assertEqual(report["empty_top_level_paragraphs"], 1)
        self.assertEqual(len(normalized), 2)
        self.assertEqual(
            normalized[1]["blocks"],
            [{"type": "paragraph", "content": text("nested")}],
        )
        self.assertEqual(canonicalize_blocks(normalized), normalized)

    def test_spacer_only_corpus_passes_but_stays_visible(self):
        # Leading, between-blocks and only-block positions: none fails the run.
        documents = [
            {
                "_id": "leading",
                "_rev": "rev-1",
                "blocks": [
                    {"type": "paragraph", "content": []},
                    {"type": "paragraph", "content": text("body")},
                ],
            },
            {
                "_id": "between",
                "_rev": "rev-1",
                "blocks": [
                    {"type": "paragraph", "content": text("a")},
                    {"type": "paragraph", "text": "  "},
                    {"type": "paragraph", "content": text("b")},
                ],
            },
            {"_id": "only", "_rev": "rev-1", "blocks": [{"type": "paragraph"}]},
        ]
        with TemporaryDirectory() as temp:
            source = Path(temp) / "in.json"
            source.write_text(json.dumps(documents))
            out = Path(temp) / "out.json"
            with out.open("w") as handle, redirect_stdout(handle):
                rc = main(["--input", str(source), "--summary-only"])
            summary = json.loads(out.read_text())

        self.assertEqual(rc, 0)
        self.assertEqual(summary["violations"], 0)
        self.assertEqual(summary["note_counts"], {"empty_paragraph_spacer": 3})
        self.assertEqual(summary["empty_top_level_paragraphs"], 3)
        self.assertNotIn("notes", summary)
        self.assertNotIn("findings", summary)

    def test_spacer_beside_a_violation_still_fails_on_the_violation(self):
        document = {
            "_id": "mixed",
            "_rev": "rev-1",
            "blocks": [
                {"type": "paragraph", "content": []},
                {"type": "callout", "text": "stranded"},
            ],
        }

        report = audit_documents([document])

        self.assertEqual(report["violation_counts"], {"callout_text_stranded": 1})
        self.assertEqual(report["note_counts"], {"empty_paragraph_spacer": 1})
        self.assertEqual(report["papers_affected"], 1)

    def test_repair_plan_still_removes_spacers_for_owner_cleanups(self):
        blocks = [
            {"type": "paragraph", "content": []},
            {"type": "paragraph", "content": text("body")},
        ]
        document = {"_id": "spacer-1", "_rev": "rev-9", "blocks": blocks}
        with TemporaryDirectory() as temp:
            plan_dir = Path(temp) / "plan"
            manifest = write_repair_plan([document], plan_dir)
            chunk = json.loads(
                (plan_dir / "mutations" / "repair-001.json").read_text()
            )

        self.assertEqual(manifest["papers_changed"], 1)
        self.assertEqual(manifest["post_repair_violations"], 0)
        self.assertEqual(manifest["post_repair_notes"], 0)
        # A plan cannot publish: the server wants each change reviewed first.
        self.assertEqual([list(m) for m in chunk["mutations"]], [["patch"]])
        self.assertEqual(manifest["then_review_and_publish_in_studio"], ["spacer-1"])
        patch = chunk["mutations"][0]["patch"]
        self.assertEqual(patch["ifRevisionID"], "rev-9")
        self.assertEqual(patch["set"]["blocks"], [blocks[1]])

    def test_non_string_paragraph_text_is_a_finding_not_a_spacer(self):
        # React and mobile render `text: 7` as "7"; web, email, CLI and TUI
        # render nothing. Not a spacer: never deleted, flagged for the owner.
        blocks = [
            {"type": "paragraph", "text": 7},
            {"type": "paragraph", "text": 0},
            {"type": "paragraph", "content": [], "text": {"value": "x"}},
            {"type": "paragraph", "text": None},
            {"type": "paragraph", "text": " \n"},
            {"type": "paragraph", "content": text("body")},
        ]
        document = {"_id": "numeric", "_rev": "rev-3", "blocks": blocks}

        report = audit_documents([document])

        self.assertEqual(
            report["violation_counts"], {"paragraph_text_not_string": 3}
        )
        self.assertEqual(report["safe_repair_violations"], 0)
        self.assertEqual(
            [item["path"] for item in report["findings"]],
            ["blocks[0].text", "blocks[1].text", "blocks[2].text"],
        )
        self.assertEqual(report["note_counts"], {"empty_paragraph_spacer": 2})
        self.assertEqual(report["empty_top_level_paragraphs"], 2)
        self.assertEqual(
            canonicalize_blocks(blocks), [blocks[0], blocks[1], blocks[2], blocks[5]]
        )

        with TemporaryDirectory() as temp:
            plan_dir = Path(temp) / "plan"
            manifest = write_repair_plan([document], plan_dir)
            chunk = json.loads(
                (plan_dir / "mutations" / "repair-001.json").read_text()
            )

        # The plan drops the two real spacers and keeps every non-string text.
        self.assertEqual(manifest["papers_changed"], 1)
        self.assertEqual(manifest["post_repair_violations"], 3)
        self.assertEqual(manifest["post_repair_notes"], 0)
        patch = chunk["mutations"][0]["patch"]
        self.assertEqual(
            patch["set"]["blocks"], [blocks[0], blocks[1], blocks[2], blocks[5]]
        )

    def test_ambiguous_wrappers_are_quarantined(self):
        document = {
            "_id": "ambiguous",
            "_rev": "rev-1",
            "blocks": [
                {
                    "type": "list",
                    "items": [{"content": text("item"), "url": "keep-me"}],
                },
                {
                    "type": "table",
                    "rows": [{"cells": [{"content": text("cell"), "span": 2}]}],
                },
            ],
        }

        report = audit_documents([document])
        self.assertEqual(report["violations"], 3)
        self.assertEqual(report["safe_repair_violations"], 1)
        self.assertEqual(report["quarantined_violations"], 2)

    def test_html_only_paper_is_not_a_structural_violation(self):
        report = audit_documents(
            [{"_id": "html-only", "_rev": "rev-1", "body_html": "<p>Valid</p>"}]
        )
        self.assertEqual(report["violations"], 0)

    def test_canonicalizer_is_lossless_and_idempotent_for_known_dialects(self):
        blocks = [
            {
                "type": "table",
                "columns": [
                    {"key": "k", "label": "Key"},
                    {"key": "why", "label": "Why"},
                ],
                "rows": [{"why": "Because", "k": "A"}],
            },
            {
                "type": "table",
                "rows": [
                    {
                        "cells": [
                            {
                                "header": True,
                                "content": [
                                    {"type": "paragraph", "content": text("Head")}
                                ],
                            }
                        ]
                    },
                    {"cells": [{"content": text("Body")}]},
                ],
            },
            {
                "type": "list",
                "items": [
                    {"content": text("flatten")},
                    {"id": "keep", "content": text("preserve wrapper")},
                ],
            },
        ]

        normalized = canonicalize_blocks(blocks)
        self.assertEqual(normalized[0]["head"], [text("Key"), text("Why")])
        self.assertEqual(normalized[0]["rows"], [[text("A"), text("Because")]])
        self.assertEqual(normalized[1]["head"], [text("Head")])
        self.assertEqual(normalized[1]["rows"], [[text("Body")]])
        self.assertEqual(normalized[2]["items"][0], text("flatten"))
        self.assertEqual(normalized[2]["items"][1], blocks[2]["items"][1])
        self.assertEqual(canonicalize_blocks(normalized), normalized)

    def test_record_table_with_structured_values_is_quarantined(self):
        blocks = [
            {
                "type": "table",
                "columns": [{"key": "proof", "label": "Proof"}],
                "rows": [{"proof": text("do not stringify this structure")}],
            }
        ]
        document = {"_id": "structured-record", "_rev": "rev-1", "blocks": blocks}

        report = audit_documents([document])

        self.assertEqual(report["violations"], 1)
        self.assertEqual(report["safe_repair_violations"], 0)
        self.assertEqual(report["quarantined_violations"], 1)
        self.assertEqual(canonicalize_blocks(blocks), blocks)

    def test_contentless_metadata_wrappers_are_not_mistaken_for_supported_ids(self):
        document = {
            "_id": "contentless",
            "_rev": "rev-1",
            "blocks": [
                {"type": "list", "items": [{"id": "item-without-content"}]},
                {"type": "table", "rows": [[{"label": "not inline content"}]]},
            ],
        }

        report = audit_documents([document])

        self.assertEqual(report["violations"], 2)
        self.assertEqual(report["safe_repair_violations"], 0)
        self.assertEqual(report["quarantined_violations"], 2)
        self.assertEqual(
            report["violation_counts"],
            {
                "list_item_object_wrapper": 1,
                "table_cell_unrenderable": 1,
            },
        )

    def test_text_wrapped_table_headers_and_cells_have_a_deterministic_repair(self):
        blocks = [
            {
                "type": "table",
                "columns": [{"text": "Surface"}, {"text": "Proof"}],
                "rows": [[{"text": "CLI"}, {"text": "visible"}]],
            }
        ]
        document = {"_id": "text-wrapped-table", "_rev": "rev-1", "blocks": blocks}

        report = audit_documents([document])
        normalized = canonicalize_blocks(blocks)

        self.assertEqual(report["violations"], 4)
        self.assertEqual(report["safe_repair_violations"], 4)
        self.assertEqual(normalized[0]["head"], [text("Surface"), text("Proof")])
        self.assertEqual(normalized[0]["rows"], [[text("CLI"), text("visible")]])
        self.assertNotIn("columns", normalized[0])

    def test_scalar_list_items_have_a_deterministic_repair(self):
        blocks = [{"type": "list", "items": ["one", 2, None]}]
        document = {"_id": "scalars", "_rev": "rev-1", "blocks": blocks}

        report = audit_documents([document])
        normalized = canonicalize_blocks(blocks)

        self.assertEqual(report["violations"], 3)
        self.assertEqual(report["safe_repair_violations"], 3)
        self.assertEqual(
            normalized[0]["items"],
            [text("one"), text("2"), []],
        )

    def test_populated_content_dialect_lists_and_tables_become_reader_visible(self):
        blocks = [
            {
                "id": "list",
                "type": "list",
                "content": [
                    {"type": "list_item", "content": text("Visible list fact")}
                ],
            },
            {
                "id": "table",
                "type": "table",
                "content": [
                    {
                        "type": "table_row",
                        "content": [
                            {
                                "type": "table_cell",
                                "header": True,
                                "content": text("Claim"),
                            }
                        ],
                    },
                    {
                        "type": "table_row",
                        "content": [
                            {
                                "type": "table_cell",
                                "header": False,
                                "content": text("Visible table fact"),
                            }
                        ],
                    },
                ],
            },
        ]
        document = {"_id": "content-dialect", "_rev": "rev-1", "blocks": blocks}

        report = audit_documents([document])
        normalized = canonicalize_blocks(blocks)

        self.assertEqual(
            report["violation_counts"],
            {"list_content_dialect": 1, "table_content_dialect": 1},
        )
        self.assertEqual(report["safe_repair_violations"], 2)
        self.assertNotIn("content", normalized[0])
        self.assertEqual(normalized[0]["items"], [text("Visible list fact")])
        self.assertNotIn("content", normalized[1])
        self.assertEqual(normalized[1]["head"], [text("Claim")])
        self.assertEqual(normalized[1]["rows"], [[text("Visible table fact")]])

    def test_boolean_table_header_promotes_the_first_row(self):
        blocks = [
            {
                "type": "table",
                "header": True,
                "rows": [
                    [text("Surface"), text("Proof")],
                    [text("TUI"), text("visible")],
                ],
            },
            {
                "type": "table",
                "header": True,
                "head": [text("Already canonical")],
                "rows": [[text("Body")]],
            },
            {
                "type": "table",
                "header": True,
                "head": [],
                "rows": [[text("Promote me")], [text("Remain body")]],
            },
        ]
        document = {"_id": "boolean-header", "_rev": "rev-1", "blocks": blocks}

        report = audit_documents([document])
        normalized = canonicalize_blocks(blocks)

        self.assertEqual(report["violation_counts"], {"table_header_boolean": 3})
        self.assertEqual(report["safe_repair_violations"], 3)
        self.assertNotIn("header", normalized[0])
        self.assertEqual(normalized[0]["head"], [text("Surface"), text("Proof")])
        self.assertEqual(normalized[0]["rows"], [[text("TUI"), text("visible")]])
        self.assertNotIn("header", normalized[1])
        self.assertEqual(normalized[1]["head"], [text("Already canonical")])
        self.assertEqual(normalized[1]["rows"], [[text("Body")]])
        self.assertNotIn("header", normalized[2])
        self.assertEqual(normalized[2]["head"], [text("Promote me")])
        self.assertEqual(normalized[2]["rows"], [[text("Remain body")]])

    def test_scalar_table_columns_become_canonical_headers(self):
        blocks = [
            {
                "type": "table",
                "columns": ["Corner", "Proof"],
                "rows": [["writer", "does not crash"]],
            }
        ]
        document = {"_id": "scalar-columns", "_rev": "rev-1", "blocks": blocks}

        report = audit_documents([document])
        normalized = canonicalize_blocks(blocks)

        self.assertEqual(
            report["violation_counts"], {"table_column_scalar_header": 1}
        )
        self.assertEqual(report["safe_repair_violations"], 1)
        self.assertNotIn("columns", normalized[0])
        self.assertEqual(normalized[0]["head"], [text("Corner"), text("Proof")])
        self.assertEqual(
            normalized[0]["rows"], [[text("writer"), text("does not crash")]]
        )

    def test_camelcase_content_dialect_and_scalar_tables_become_canonical(self):
        blocks = [
            {
                "type": "list",
                "content": [
                    {
                        "type": "listItem",
                        "content": [
                            {"type": "paragraph", "content": text("Nested item")}
                        ],
                    }
                ],
            },
            {
                "type": "table",
                "content": [
                    {
                        "type": "tableRow",
                        "content": [
                            {
                                "type": "tableCell",
                                "header": True,
                                "content": [
                                    {
                                        "type": "paragraph",
                                        "content": text("Nested head"),
                                    }
                                ],
                            }
                        ],
                    },
                    {
                        "type": "tableRow",
                        "content": [
                            {
                                "type": "tableCell",
                                "header": False,
                                "content": [
                                    {
                                        "type": "paragraph",
                                        "content": text("Nested body"),
                                    }
                                ],
                            }
                        ],
                    },
                ],
            },
            {
                "type": "table",
                "headers": ["Surface", "Proof"],
                "rows": [["CLI", "visible"]],
            },
            {
                "type": "table",
                "header": ["Surface", "Proof"],
                "rows": [["TUI", "visible"]],
            },
        ]

        normalized = canonicalize_blocks(blocks)

        self.assertEqual(normalized[0]["items"], [text("Nested item")])
        self.assertEqual(normalized[1]["head"], [text("Nested head")])
        self.assertEqual(normalized[1]["rows"], [[text("Nested body")]])
        self.assertEqual(normalized[2]["head"], [text("Surface"), text("Proof")])
        self.assertEqual(
            normalized[2]["rows"],
            [[text("CLI"), text("visible")]],
        )
        self.assertEqual(normalized[3]["head"], [text("Surface"), text("Proof")])
        self.assertEqual(
            normalized[3]["rows"],
            [[text("TUI"), text("visible")]],
        )

    def test_expanded_live_census_dialects_are_recursive_lossless_and_idempotent(self):
        blocks = [
            {
                "type": "expandable",
                "children": [
                    {
                        "type": "bulletList",
                        "items": [json.dumps(text("camel alias"))],
                    },
                    {
                        "type": "bullet_list",
                        "items": [json.dumps(text("snake alias"))],
                    },
                    {
                        "type": "bulleted_list",
                        "content": [
                            {"type": "list_item", "content": text("bulleted alias")}
                        ],
                    },
                    {
                        "type": "ordered-list",
                        "items": [json.dumps(text("ordered alias"))],
                    },
                    {
                        "type": "list",
                        "content": [
                            {"type": "listItem", "content": text("content list")}
                        ],
                    },
                    {
                        "type": "table",
                        "content": {
                            "header": ["Surface", "Proof"],
                            "rows": [["TUI", "visible"]],
                        },
                    },
                    {
                        "type": "table",
                        "content": [
                            {
                                "type": "tableRow",
                                "content": [
                                    {
                                        "type": "tableCell",
                                        "header": True,
                                        "content": text("Claim"),
                                    }
                                ],
                            },
                            {
                                "type": "tableRow",
                                "content": [
                                    {
                                        "type": "tableCell",
                                        "content": text("proven"),
                                    }
                                ],
                            },
                        ],
                    },
                ],
            }
        ]
        document = {"_id": "expanded-live-dialects", "_rev": "r1", "blocks": blocks}

        report = audit_documents([document])
        normalized = canonicalize_blocks(blocks)
        children = normalized[0]["children"]

        self.assertEqual(
            report["violation_counts"],
            {
                "list_alias_dialect": 4,
                "list_content_dialect": 1,
                "table_content_dialect": 2,
            },
        )
        self.assertEqual(report["safe_repair_violations"], 7)
        self.assertEqual([child["type"] for child in children[:5]], ["list"] * 5)
        self.assertEqual(children[0]["items"], [text("camel alias")])
        self.assertEqual(children[1]["items"], [text("snake alias")])
        self.assertEqual(children[2]["items"], [text("bulleted alias")])
        self.assertEqual(children[3]["items"], [text("ordered alias")])
        self.assertTrue(children[3]["ordered"])
        self.assertEqual(children[4]["items"], [text("content list")])
        self.assertEqual(children[5]["head"], [text("Surface"), text("Proof")])
        self.assertEqual(children[5]["rows"], [[text("TUI"), text("visible")]])
        self.assertEqual(children[6]["head"], [text("Claim")])
        self.assertEqual(children[6]["rows"], [[text("proven")]])
        self.assertEqual(canonicalize_blocks(normalized), normalized)

    def test_ambiguous_expanded_dialect_is_quarantined_without_mutation(self):
        blocks = [
            {
                "type": "bulletList",
                "items": [{"payload": "unknown item contract"}],
            }
        ]
        report = audit_documents(
            [{"_id": "ambiguous-alias", "_rev": "r1", "blocks": blocks}]
        )

        self.assertEqual(report["violation_counts"], {"list_alias_dialect": 1})
        self.assertEqual(report["safe_repair_violations"], 0)
        self.assertEqual(report["quarantined_violations"], 1)
        self.assertEqual(canonicalize_blocks(blocks), blocks)

    def test_repair_plan_has_exact_backups_and_revision_fences(self):
        document = {
            "_id": "paper-1",
            "_rev": "rev-1",
            "blocks": [{"type": "callout", "text": "Visible"}],
        }
        with TemporaryDirectory() as temp:
            plan_dir = Path(temp) / "plan"
            manifest = write_repair_plan([document], plan_dir)
            payload = __import__("json").loads(
                (plan_dir / "mutations" / "repair-001.json").read_text()
            )
            patch = payload["mutations"][0]["patch"]
            self.assertEqual(manifest["papers_changed"], 1)
            self.assertEqual(patch["ifRevisionID"], "rev-1")
            self.assertEqual(patch["set"]["blocks"][0]["content"], text("Visible"))
            self.assertEqual(len(payload["mutations"]), 1)
            self.assertTrue((plan_dir / "backups" / "paper-1.json").exists())

    def test_repair_plan_does_not_mutate_audit_clean_documents(self):
        document = {
            "_id": "audit-clean-legacy-head",
            "_rev": "rev-1",
            "blocks": [
                {
                    "type": "table",
                    "head": ["Heading"],
                    "rows": [[text("Body")]],
                }
            ],
        }
        self.assertEqual(audit_documents([document])["safe_repair_violations"], 0)
        self.assertNotEqual(canonicalize_blocks(document["blocks"]), document["blocks"])

        with TemporaryDirectory() as temp:
            plan_dir = Path(temp) / "plan"
            manifest = write_repair_plan([document], plan_dir)

            self.assertEqual(manifest["papers_changed"], 0)
            self.assertEqual(manifest["backup_documents"], 0)
            self.assertEqual(manifest["mutation_chunks"], 0)
            self.assertFalse((plan_dir / "backups" / f"{document['_id']}.json").exists())

    # #36526: shapes the spec, the paper editor and the Markdown import write,
    # and that compose.ex and pdrender both render, are not violations.
    def test_spec_list_items_and_aligned_cells_are_clean(self):
        blocks = [
            {
                "type": "list",
                "task": True,
                "items": [
                    {"content": text("done"), "checked": True},
                    {"text": "open", "checked": False},
                    {"id": "li-1", "content": text("with id"), "checked": False},
                ],
            },
            {
                "type": "list",
                "items": [
                    {
                        "content": text("parent"),
                        "children": [
                            {
                                "type": "list",
                                "ordered": True,
                                "items": [
                                    text("child"),
                                    {"content": text("grandchild"), "children": []},
                                ],
                            }
                        ],
                    }
                ],
            },
            {
                "type": "table",
                "head": [text("Name"), {"content": text("Count"), "align": "right"}],
                "rows": [
                    [text("a"), {"content": text("1"), "align": "right"}],
                    [{"text": "b", "align": "center"}, text("2")],
                ],
            },
        ]
        document = {"_id": "spec-shapes", "_rev": "rev-1", "blocks": blocks}

        report = audit_documents([document])

        self.assertEqual(report["violations"], 0, report["findings"])
        self.assertEqual(canonicalize_blocks(blocks), blocks)

    def test_bad_list_items_and_cells_still_fail(self):
        document = {
            "_id": "still-bad",
            "_rev": "rev-1",
            "blocks": [
                {
                    "type": "list",
                    "items": [
                        {"content": text("x"), "checked": "yes"},
                        {"checked": True},
                        {"content": text("x"), "attrs": {"level": 1}},
                        {
                            "content": text("parent"),
                            "children": [
                                {"type": "paragraph", "content": text("skipped by CLI")},
                                {"type": "list", "items": [{"content": text("bare")}]},
                            ],
                        },
                    ],
                },
                {
                    "type": "table",
                    "rows": [
                        [
                            {"content": text("x"), "align": 3},
                            {"content": text("x"), "colspan": 2},
                            {"value": "x", "align": "right"},
                        ]
                    ],
                },
            ],
        }

        report = audit_documents([document])
        by_path = {item["path"]: item for item in report["findings"]}

        self.assertEqual(
            {path: item["kind"] for path, item in by_path.items()},
            {
                "blocks[0].items[0]": "list_item_object_wrapper",
                "blocks[0].items[1]": "list_item_object_wrapper",
                "blocks[0].items[2]": "list_item_object_wrapper",
                "blocks[0].items[3].children[0]": "list_item_child_not_list",
                "blocks[0].items[3].children[1].items[0]": "list_item_object_wrapper",
                "blocks[1].rows[0].cells[0]": "table_cell_unrenderable",
                "blocks[1].rows[0].cells[1]": "table_cell_unrenderable",
                "blocks[1].rows[0].cells[2]": "table_cell_unrenderable",
            },
        )
        # Only the bare nested {content} wrapper has a lossless repair.
        self.assertEqual(
            sorted(path for path, item in by_path.items() if item["safe_repair"]),
            ["blocks[0].items[3].children[1].items[0]"],
        )

    def test_malformed_children_and_cells_are_findings_not_crashes(self):
        document = {
            "_id": "malformed",
            "_rev": "rev-1",
            "blocks": [
                {
                    "type": "list",
                    "items": [
                        {"content": text("x"), "children": "not a list"},
                        {
                            "content": text("parent"),
                            "children": [
                                {"type": ["list"], "items": []},
                                "loose",
                                {"type": "list", "items": "x"},
                            ],
                        },
                        {"id": 7, "content": text("x")},
                    ],
                },
                {
                    "type": "table",
                    "rows": [
                        [{"content": text("web"), "text": "mobile", "align": "right"}],
                        {"cells": [{"content": text("kept"), "align": "center"}]},
                    ],
                },
            ],
        }

        report = audit_documents([document])

        self.assertEqual(
            sorted((item["path"], item["kind"]) for item in report["findings"]),
            [
                ("blocks[0].items[0]", "list_item_object_wrapper"),
                ("blocks[0].items[1].children[0]", "list_item_child_not_list"),
                ("blocks[0].items[1].children[1]", "block_not_object"),
                ("blocks[0].items[1].children[1]", "list_item_child_not_list"),
                ("blocks[0].items[1].children[2]", "list_content_dialect"),
                ("blocks[0].items[1].children[2]", "list_item_child_not_list"),
                ("blocks[0].items[2]", "list_item_object_wrapper"),
                ("blocks[1].rows[0].cells[0]", "table_cell_unrenderable"),
                ("blocks[1].rows[1]", "table_row_object_wrapper"),
            ],
        )
        # Canonicalising keeps both cells whole: the refused one is not
        # rewritten to its text, and unwrapping the {cells} row keeps align.
        rows = canonicalize_blocks(document["blocks"])[1]["rows"]
        self.assertEqual(rows[0], document["blocks"][1]["rows"][0])
        self.assertEqual(rows[1], [{"content": text("kept"), "align": "center"}])

    def test_nested_wrapper_is_repaired_inside_a_kept_item(self):
        blocks = [
            {
                "type": "list",
                "items": [
                    {
                        "content": text("parent"),
                        "children": [
                            {"type": "list", "items": [{"content": text("bare")}]}
                        ],
                    }
                ],
            }
        ]
        document = {"_id": "nested-repair", "_rev": "rev-1", "blocks": blocks}

        with TemporaryDirectory() as directory:
            manifest = write_repair_plan([document], Path(directory) / "plan")

        self.assertEqual(manifest["papers_changed"], 1)
        self.assertEqual(manifest["post_repair_violations"], 0)
        normalized = canonicalize_blocks(blocks)
        self.assertEqual(
            normalized[0]["items"][0]["children"][0]["items"], [text("bare")]
        )


if __name__ == "__main__":
    unittest.main()

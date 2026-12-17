import assert from "node:assert/strict";
import test from "node:test";

import { csvCell, csvDocument, csvRow } from "./csv.js";

test("CSV menetralkan formula injection dan mengutip karakter khusus", () => {
  assert.equal(csvCell("=SUM(A1:A2)"), "'=SUM(A1:A2)");
  assert.equal(csvCell("+cmd"), "'+cmd");
  assert.equal(csvCell("-1+2"), "'-1+2");
  assert.equal(csvCell("@user"), "'@user");
  assert.equal(csvCell('Budi "Bud"'), '"Budi ""Bud"""');
  assert.equal(csvCell("baris\nbaru"), '"baris\nbaru"');
  assert.equal(csvCell(12.5), "12.5");
  assert.equal(csvCell(null), "");
  assert.equal(csvCell(true), "true");
});

test("CSV document memakai CRLF konsisten dan lengkap", () => {
  const doc = csvDocument("a,b", [csvRow(["x,y", 2]), csvRow(["=1", "z"])]);
  assert.equal(doc, 'a,b\r\n"x,y",2\r\n\'=1,z\r\n');
});

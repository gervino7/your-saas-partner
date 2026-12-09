"""Fabrique les fichiers Office utilisés par les essais de l'aperçu
(src/components/documents/ApercuOffice.test.tsx).

    pip install python-docx openpyxl python-pptx
    python outils/essais/fabriquer-echantillons.py <dossier>
    ECHANTILLONS=<dossier> npx vitest run
"""
import datetime
import os
import sys
import zipfile

import docx
import openpyxl
import pptx

dossier = sys.argv[1] if len(sys.argv) > 1 else "echantillons"
os.makedirs(dossier, exist_ok=True)
chemin = lambda nom: os.path.join(dossier, nom)

# Word
d = docx.Document()
d.add_heading("Rapport de mission", 1)
d.add_paragraph("Constat principal : écart de stock.")
t = d.add_table(rows=2, cols=2)
t.cell(0, 0).text, t.cell(0, 1).text = "Poste", "Montant"
t.cell(1, 0).text, t.cell(1, 1).text = "Stock", "1 200"
d.add_paragraph().add_run("lien")
d.save(chemin("essai.docx"))

# Word piégé : un lien javascript: doit être neutralisé à l'affichage
with zipfile.ZipFile(chemin("essai.docx")) as zin, zipfile.ZipFile(chemin("piege.docx"), "w") as zout:
    for it in zin.infolist():
        data = zin.read(it.filename)
        if it.filename == "word/document.xml":
            data = data.replace(b"<w:r><w:t>lien</w:t></w:r>",
                                b'<w:hyperlink r:id="rIdX"><w:r><w:t>clic</w:t></w:r></w:hyperlink>')
        if it.filename == "word/_rels/document.xml.rels":
            data = data.replace(b"</Relationships>",
                                b'<Relationship Id="rIdX" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="javascript:alert(1)" TargetMode="External"/></Relationships>')
        zout.writestr(it, data)

# Excel : deux feuilles
wb = openpyxl.Workbook()
ws = wb.active
ws.title = "Bilan"
ws.append(["Compte", "Solde"])
ws.append(["401", 1500.5])
ws["C2"] = "=B2*2"
wb.create_sheet("Annexe")["A1"] = "Note"
wb.save(chemin("essai.xlsx"))

# Excel : dates, booléens, accents, cellules éloignées, troncature
wb = openpyxl.Workbook()
ws = wb.active
ws.title = "Données"
ws.append(["Date", "Montant", "Ok", "Texte"])
ws.append([datetime.date(2026, 12, 8), 0.1 + 0.2, True, "Été"])
ws["A2"].number_format = "dd/mm/yyyy"
ws["B3"] = 1234567
ws["E40"] = "loin"
ws.cell(row=600, column=1, value="hors limite")
wb.save(chemin("formats.xlsx"))

# PowerPoint
pr = pptx.Presentation()
s = pr.slides.add_slide(pr.slide_layouts[1])
s.shapes.title.text = "Synthèse"
s.placeholders[1].text = "Point 1\nPoint 2"
pr.slides.add_slide(pr.slide_layouts[5]).shapes.title.text = "Conclusion"
pr.save(chemin("essai.pptx"))

print("échantillons écrits dans", dossier)

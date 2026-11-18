import unittest,sys,tempfile,json
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'Resources'))
from worker import redact,prepare,convert,burn
from organizer import validate
import fitz
from PIL import Image
class UtilityTests(unittest.TestCase):
 def test_pdf_irreversible_with_rotation(self):
  with tempfile.TemporaryDirectory() as tmp:
   p=Path(tmp);doc=fitz.open()
   for rot in [0,90,180,270]:
    page=doc.new_page(width=200,height=300);page.insert_text((25,50),'TOP SECRET 12345');page.set_rotation(rot);page.add_text_annot((20,80),'hidden secret')
   doc.set_metadata({'subject':'metadata secret'});doc.save(p/'source.pdf');doc.close()
   redact(str(p/'source.pdf'),str(p/'out.pdf'),{str(i):[[0,0,1,.6]] for i in range(4)})
   with fitz.open(p/'out.pdf') as out:
    self.assertEqual(len(out),4)
    self.assertFalse(out.metadata.get('subject'))
    for page in out:
     self.assertEqual(page.get_text(),'');self.assertEqual(list(page.annots() or []),[])
     pix=page.get_pixmap();self.assertEqual(pix.pixel(pix.width//2,pix.height//4),(0,0,0))
   with fitz.open(p/'source.pdf') as src:self.assertIn('TOP SECRET',src[0].get_text())
 def test_png_exact_pixels_and_clean_metadata(self):
  with tempfile.TemporaryDirectory() as tmp:
   p=Path(tmp);im=Image.new('RGB',(100,100),'white');im.save(p/'input.png');redact(str(p/'input.png'),str(p/'output.png'),{'0':[[.2,.3,.4,.2]]})
   with Image.open(p/'output.png') as out:
    self.assertEqual(out.getpixel((20,30)),(0,0,0));self.assertEqual(out.getpixel((59,49)),(0,0,0));self.assertEqual(out.getpixel((60,50)),(255,255,255));self.assertFalse(out.info)
 def test_preserve_original(self):
  with self.assertRaises(ValueError):redact('/tmp/a.png','/tmp/a.png',{})
 def test_path_traversal_rejected(self):
  for folder in ['../x','/tmp','.','a/b','a\\b','Recently Deleted']:
   with self.assertRaises(ValueError):validate([{'id':'a','folder':folder}],[{'id':'a'}])
 def test_unknown_and_duplicate_plan_rejected(self):
  with self.assertRaises(ValueError):validate([{'id':'bad','folder':'Files'}],[{'id':'a'}])
  with self.assertRaises(ValueError):validate([{'id':'a','folder':'Files'}]*2,[{'id':'a'}])
 def test_image_conversion_collision(self):
  with tempfile.TemporaryDirectory() as tmp:
   p=Path(tmp);Image.new('RGB',(20,20),'red').save(p/'test.png');(p/'test.jpg').write_bytes(b'original');r=convert(str(p/'test.png'),'jpg',tmp);self.assertNotEqual(r['path'],str(p/'test.jpg'));self.assertEqual((p/'test.jpg').read_bytes(),b'original');Image.open(r['path']).verify()
if __name__=='__main__':unittest.main()

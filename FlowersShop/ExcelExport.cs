using System.Data;
using System.Globalization;
using System.IO.Compression;
using System.Text;
using System.Xml;

namespace FlowersShop;

internal static class ExcelExport
{
    private const string Spreadsheet="http://schemas.openxmlformats.org/spreadsheetml/2006/main";

    internal static void Write(string path,DataTable table,string title,string note)
    {
        string temporary=path+"."+Guid.NewGuid().ToString("N")+".tmp";
        try
        {
            using(FileStream stream=new(temporary,FileMode.CreateNew,FileAccess.Write))
            using(ZipArchive archive=new(stream,ZipArchiveMode.Create))
            {
                Part(archive,"[Content_Types].xml","""
                    <?xml version="1.0" encoding="utf-8"?>
                    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
                    <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
                    <Default Extension="xml" ContentType="application/xml"/>
                    <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
                    <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
                    <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>
                    </Types>
                    """);
                Part(archive,"_rels/.rels","""
                    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
                    <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
                    </Relationships>
                    """);
                Part(archive,"xl/workbook.xml","""
                    <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
                    <sheets><sheet name="Отчёт" sheetId="1" r:id="rId1"/></sheets></workbook>
                    """);
                Part(archive,"xl/_rels/workbook.xml.rels","""
                    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
                    <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
                    <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
                    </Relationships>
                    """);
                Part(archive,"xl/styles.xml","""
                    <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
                    <fonts count="2"><font><sz val="11"/><name val="Segoe UI"/></font><font><b/><color rgb="FFFFFFFF"/><sz val="11"/><name val="Segoe UI"/></font></fonts>
                    <fills count="3"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill><fill><patternFill patternType="solid"><fgColor rgb="FF356647"/></patternFill></fill></fills>
                    <borders count="1"><border/></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
                    <cellXfs count="4"><xf xfId="0" numFmtId="0" fontId="0" fillId="0" borderId="0"/><xf xfId="0" numFmtId="0" fontId="1" fillId="2" borderId="0" applyFill="1" applyFont="1"><alignment wrapText="1"/></xf>
                    <xf xfId="0" numFmtId="22" fontId="0" fillId="0" borderId="0" applyNumberFormat="1"/><xf xfId="0" numFmtId="4" fontId="0" fillId="0" borderId="0" applyNumberFormat="1"/></cellXfs>
                    <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>
                    """);
                using Stream sheet=archive.CreateEntry("xl/worksheets/sheet1.xml").Open();
                using XmlWriter xml=XmlWriter.Create(sheet,new XmlWriterSettings { Encoding=new UTF8Encoding(false),Indent=false });
                DataColumn[] columns=table.Columns.Cast<DataColumn>().Where(c=>!c.ColumnName.StartsWith('_')).ToArray();
                xml.WriteStartElement("worksheet",Spreadsheet);
                xml.WriteStartElement("cols",Spreadsheet);
                for(int i=0;i<columns.Length;i++)
                {
                    xml.WriteStartElement("col",Spreadsheet);
                    xml.WriteAttributeString("min",(i+1).ToString(CultureInfo.InvariantCulture));
                    xml.WriteAttributeString("max",(i+1).ToString(CultureInfo.InvariantCulture));
                    xml.WriteAttributeString("width",Math.Clamp(columns[i].ColumnName.Length+8,18,55).ToString(CultureInfo.InvariantCulture));
                    xml.WriteAttributeString("customWidth","1");xml.WriteEndElement();
                }
                xml.WriteEndElement();xml.WriteStartElement("sheetData",Spreadsheet);
                Row(xml,1,[title],false);
                Row(xml,2,[note],false);
                Row(xml,4,columns.Select(c=>(object)c.ColumnName).ToArray(),true);
                for(int i=0;i<table.Rows.Count;i++) Row(xml,i+5,columns.Select(c=>table.Rows[i][c]).ToArray(),false);
                xml.WriteEndElement();xml.WriteEndElement();
            }
            File.Move(temporary,path,true);
        }
        finally { if(File.Exists(temporary)) File.Delete(temporary); }
    }

    private static void Part(ZipArchive archive,string name,string content)
    {
        using Stream stream=archive.CreateEntry(name).Open();
        using StreamWriter writer=new(stream,new UTF8Encoding(false));
        writer.Write(content);
    }

    private static void Row(XmlWriter xml,int index,object[] values,bool header)
    {
        xml.WriteStartElement("row",Spreadsheet);xml.WriteAttributeString("r",index.ToString(CultureInfo.InvariantCulture));
        if(header) { xml.WriteAttributeString("ht","32");xml.WriteAttributeString("customHeight","1"); }
        for(int i=0;i<values.Length;i++)
        {
            object value=values[i];
            xml.WriteStartElement("c",Spreadsheet);
            xml.WriteAttributeString("r",Column(i+1)+index.ToString(CultureInfo.InvariantCulture));
            if(header) xml.WriteAttributeString("s","1");
            else if(value is DateTime) xml.WriteAttributeString("s","2");
            else if(value is decimal or double or float) xml.WriteAttributeString("s","3");
            if(value is DateTime date)
                xml.WriteElementString("v",Spreadsheet,date.ToOADate().ToString(CultureInfo.InvariantCulture));
            else if(value is bool flag)
            { xml.WriteAttributeString("t","b");xml.WriteElementString("v",Spreadsheet,flag ? "1" : "0"); }
            else if(value is decimal or int or long or short or double or float)
                xml.WriteElementString("v",Spreadsheet,Convert.ToString(value,CultureInfo.InvariantCulture));
            else
            {
                xml.WriteAttributeString("t","inlineStr");xml.WriteStartElement("is",Spreadsheet);xml.WriteStartElement("t",Spreadsheet);
                xml.WriteAttributeString("xml","space",null,"preserve");
                xml.WriteString(new string((Convert.ToString(value) ?? "").Where(XmlConvert.IsXmlChar).Take(32767).ToArray()));
                xml.WriteEndElement();xml.WriteEndElement();
            }
            xml.WriteEndElement();
        }
        xml.WriteEndElement();
    }

    private static string Column(int index)
    {
        string result="";
        while(index>0) { index--;result=(char)('A'+index%26)+result;index/=26; }
        return result;
    }
}

# Keep filenames and converter diagnostics as data when displaying or exporting.
function ConvertTo-SafeExternalText([string]$Text) {
    return [regex]::Replace($Text,'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]','')
}

function ConvertTo-SafeExternalLine([string]$Text) {
    # Trusted result rows and logs must stay one visible line. Escape controls
    # without losing filename identity; filesystem paths and CSV stay unchanged.
    # Avoid creating a replacement callback for every ordinary report row.
    $controls='[\x00-\x1f\x7f-\x9f\u061c\u200e\u200f\u2028-\u202e\u2066-\u2069]'
    if (-not [regex]::IsMatch($Text,$controls)) {return $Text}
    return [regex]::Replace($Text,$controls,{
        param($match) '\u{0:X4}' -f [int][char]$match.Value
    })
}

function ConvertTo-SafeReportRow {
    param([Parameter(Mandatory=$true,ValueFromPipeline=$true)][psobject]$InputObject,
          [Collections.Specialized.OrderedDictionary]$Columns)
    process {
        $row=[ordered]@{}
        $properties=$InputObject.PSObject.Properties
        $fields=$properties
        if ($null -ne $Columns) {$fields=$Columns.GetEnumerator()}
        foreach ($field in $fields) {
            if ($null -eq $Columns) {$name=$field.Name;$value=$field.Value}
            else {
                $name=$field.Key;$source=$properties[$field.Value]
                $value=$null
                if ($null -ne $source) {$value=$source.Value}
            }
            if ($value -is [string] -and $value -match '^[\s\x00-\x1f]*[=+@\-\uFF1D\uFF0B\uFF0D\uFF20]') {
                # CSV quoting protects delimiters, not spreadsheet formulas.
                # Prefix only the exported field; real paths and result objects
                # retain their exact names for conversion and source verification.
                $value="'"+$value
            }
            $row[$name]=$value
        }
        [pscustomobject]$row
    }
}

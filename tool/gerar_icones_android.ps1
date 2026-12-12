# Gera os icones Android do Unitec OS a partir de branding/icone_unitec_os.jpg.
# Uso: powershell -File tool\gerar_icones_android.ps1
#  - mipmap-*/ic_launcher.png            : icone legado (quadrado arredondado)
#  - mipmap-*/ic_launcher_foreground.png : camada frontal do icone adaptativo (108dp)
#  - mipmap-*/ic_launcher_background.png : camada de fundo do icone adaptativo (108dp)
# O conteudo (prancheta + engrenagem + texto) fica dentro da zona segura de 66dp,
# entao nenhuma mascara de launcher (circulo, squircle, quadrado) corta a imagem.
$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$Fonte = Join-Path $Root 'branding\icone_unitec_os.jpg'
$Res = Join-Path $Root 'android\app\src\main\res'
if (-not (Test-Path $Fonte)) { throw "Imagem de origem ausente: $Fonte" }

Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;

public static class UnitecIconGen
{
    // Recorte interno do JPG (remove a margem branca de ~8px e os cantos brancos).
    const int Corte = 14;

    static Bitmap Arte(string path)
    {
        using (var src = new Bitmap(path))
        {
            int a = src.Width - 2 * Corte;
            var bmp = new Bitmap(a, a, PixelFormat.Format32bppArgb);
            using (var g = Graphics.FromImage(bmp))
            {
                g.DrawImage(src, new Rectangle(0, 0, a, a), new Rectangle(Corte, Corte, a, a), GraphicsUnit.Pixel);
            }
            return bmp;
        }
    }

    static void Salvar(Bitmap bmp, string destino, int tamanho)
    {
        using (var outBmp = new Bitmap(tamanho, tamanho, PixelFormat.Format32bppArgb))
        using (var g = Graphics.FromImage(outBmp))
        {
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.SmoothingMode = SmoothingMode.HighQuality;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
            g.Clear(Color.Transparent);
            g.DrawImage(bmp, new Rectangle(0, 0, tamanho, tamanho));
            outBmp.Save(destino, ImageFormat.Png);
        }
    }

    // Icone legado: arte inteira com cantos arredondados transparentes.
    public static void Legado(string fonte, string destino, int tamanho)
    {
        using (var arte = Arte(fonte))
        using (var mestre = new Bitmap(1024, 1024, PixelFormat.Format32bppArgb))
        {
            using (var g = Graphics.FromImage(mestre))
            {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                g.PixelOffsetMode = PixelOffsetMode.HighQuality;
                g.Clear(Color.Transparent);
                float r = 1024f * 0.2f;
                using (var path = new GraphicsPath())
                {
                    path.AddArc(0, 0, 2 * r, 2 * r, 180, 90);
                    path.AddArc(1024 - 2 * r, 0, 2 * r, 2 * r, 270, 90);
                    path.AddArc(1024 - 2 * r, 1024 - 2 * r, 2 * r, 2 * r, 0, 90);
                    path.AddArc(0, 1024 - 2 * r, 2 * r, 2 * r, 90, 90);
                    path.CloseAllFigures();
                    g.SetClip(path);
                    g.DrawImage(arte, new Rectangle(0, 0, 1024, 1024));
                }
            }
            Salvar(mestre, destino, tamanho);
        }
    }

    const int M = 1728;            // 108dp x 16
    // Medido na arte: o menor circulo que envolve todo o conteudo (prancheta, engrenagem,
    // texto) tem raio ~480/1024 e centro em (519,579)/1024. A zona segura do icone
    // adaptativo e um circulo de 66dp (raio 33dp = 30,6% da camada de 108dp), logo:
    // arte = 0,306 / 0,469 ~ 65% da camada, com o centro do conteudo no centro da camada.
    const double Escala = 0.65;
    const double ConteudoX = 505.0;  // centro do conteudo em pixels da arte recortada (996 px)
    const double ConteudoY = 565.0;

    static Rectangle RetArte()
    {
        int s = (int)Math.Round(M * Escala);
        double k = s / 996.0;
        int left = (int)Math.Round(M / 2.0 - ConteudoX * k);
        int top = (int)Math.Round(M / 2.0 - ConteudoY * k);
        return new Rectangle(left, top, s, s);
    }

    // Distancia (px) para dentro do retangulo arredondado da arte (negativa fora dele).
    static double DistInterna(int x, int y, Rectangle r)
    {
        double rr = 0.21 * r.Width;
        double cx = r.Left + r.Width / 2.0, cy = r.Top + r.Height / 2.0;
        double hx = r.Width / 2.0 - rr, hy = r.Height / 2.0 - rr;
        double qx = Math.Max(Math.Abs(x - cx) - hx, 0), qy = Math.Max(Math.Abs(y - cy) - hy, 0);
        double sdf = Math.Sqrt(qx * qx + qy * qy) - rr;
        if (Math.Abs(x - cx) <= hx && Math.Abs(y - cy) <= hy) sdf = Math.Max(Math.Abs(x - cx) - r.Width / 2.0, Math.Abs(y - cy) - r.Height / 2.0);
        return -sdf;
    }

    // Camada frontal: arte com borda esmaecida (transparente fora), sobre o fundo gerado.
    public static void Frente(string fonte, string destino, int tamanho)
    {
        using (var arte = Arte(fonte))
        using (var mestre = new Bitmap(M, M, PixelFormat.Format32bppArgb))
        {
            var r = RetArte();
            using (var g = Graphics.FromImage(mestre))
            {
                g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                g.PixelOffsetMode = PixelOffsetMode.HighQuality;
                g.Clear(Color.Transparent);
                g.DrawImage(arte, r);
            }
            var data = mestre.LockBits(new Rectangle(0, 0, M, M), ImageLockMode.ReadWrite, PixelFormat.Format32bppArgb);
            int bytes = Math.Abs(data.Stride) * M;
            var buf = new byte[bytes];
            System.Runtime.InteropServices.Marshal.Copy(data.Scan0, buf, 0, bytes);
            double banda = r.Width * 0.12;
            double corte = r.Width * 0.035;   // descarta a margem clara do JPG e os cantos
            for (int y = 0; y < M; y++)
            {
                for (int x = 0; x < M; x++)
                {
                    double d = DistInterna(x, y, r) - corte;
                    double a;
                    if (d <= 0) a = 0;
                    else if (d >= banda) a = 1;
                    else { double t = d / banda; a = t * t * (3 - 2 * t); }
                    int i = y * data.Stride + x * 4 + 3;
                    buf[i] = (byte)Math.Round(buf[i] * a);
                }
            }
            System.Runtime.InteropServices.Marshal.Copy(buf, 0, data.Scan0, bytes);
            mestre.UnlockBits(data);
            Salvar(mestre, destino, tamanho);
        }
    }

    // Camada de fundo: degrade suave ajustado (plano por minimos quadrados) a amostras de
    // cor da arte em pontos SEM conteudo (acima da prancheta, laterais e abaixo do texto).
    // Assim o fundo nao carrega listras nem sombras do desenho e casa com a borda da arte.
    static readonly int[][] Amostras = new int[][] {
        new[] { 300, 70 }, new[] { 512, 70 }, new[] { 724, 70 },
        new[] { 50, 400 }, new[] { 50, 620 }, new[] { 975, 400 }, new[] { 975, 620 },
        new[] { 300, 985 }, new[] { 512, 985 }, new[] { 724, 985 }
    };

    public static void Fundo(string fonte, string destino, int tamanho)
    {
        using (var arte = Arte(fonte))
        using (var mestre = new Bitmap(M, M, PixelFormat.Format32bppArgb))
        {
            int n = Amostras.Length;
            var X = new double[n]; var Y = new double[n]; var C = new double[3][];
            for (int c = 0; c < 3; c++) C[c] = new double[n];
            for (int i = 0; i < n; i++)
            {
                int ox = Amostras[i][0] - Corte, oy = Amostras[i][1] - Corte;
                double sr = 0, sg = 0, sb = 0; int q = 0;
                for (int dy = -5; dy <= 5; dy++)
                    for (int dx = -5; dx <= 5; dx++)
                    {
                        var px = arte.GetPixel(ox + dx, oy + dy);
                        sr += px.R; sg += px.G; sb += px.B; q++;
                    }
                X[i] = ox / (double)arte.Width; Y[i] = oy / (double)arte.Height;
                C[0][i] = sr / q; C[1][i] = sg / q; C[2][i] = sb / q;
            }
            // Normal equations para c = a + b*x + d*y
            double sx = 0, sy = 0, sxx = 0, syy = 0, sxy = 0;
            for (int i = 0; i < n; i++) { sx += X[i]; sy += Y[i]; sxx += X[i] * X[i]; syy += Y[i] * Y[i]; sxy += X[i] * Y[i]; }
            var coef = new double[3][];
            for (int c = 0; c < 3; c++)
            {
                double s0 = 0, s1 = 0, s2 = 0;
                for (int i = 0; i < n; i++) { s0 += C[c][i]; s1 += C[c][i] * X[i]; s2 += C[c][i] * Y[i]; }
                coef[c] = Resolver3(new double[,] { { n, sx, sy }, { sx, sxx, sxy }, { sy, sxy, syy } }, new[] { s0, s1, s2 });
            }
            var r = RetArte();
            var data = mestre.LockBits(new Rectangle(0, 0, M, M), ImageLockMode.WriteOnly, PixelFormat.Format32bppArgb);
            var buf = new byte[Math.Abs(data.Stride) * M];
            for (int y = 0; y < M; y++)
            {
                double v = Math.Min(Math.Max((y - r.Top) / (double)r.Height, 0), 1);
                for (int x = 0; x < M; x++)
                {
                    double u = Math.Min(Math.Max((x - r.Left) / (double)r.Width, 0), 1);
                    int i = y * data.Stride + x * 4;
                    for (int c = 0; c < 3; c++)
                    {
                        double val = coef[c][0] + coef[c][1] * u + coef[c][2] * v;
                        buf[i + (2 - c)] = (byte)Math.Max(0, Math.Min(255, Math.Round(val)));
                    }
                    buf[i + 3] = 255;
                }
            }
            System.Runtime.InteropServices.Marshal.Copy(buf, 0, data.Scan0, buf.Length);
            mestre.UnlockBits(data);
            Salvar(mestre, destino, tamanho);
        }
    }

    static double[] Resolver3(double[,] a, double[] b)
    {
        var m = new double[3, 4];
        for (int i = 0; i < 3; i++) { for (int j = 0; j < 3; j++) m[i, j] = a[i, j]; m[i, 3] = b[i]; }
        for (int col = 0; col < 3; col++)
        {
            int piv = col;
            for (int i = col + 1; i < 3; i++) if (Math.Abs(m[i, col]) > Math.Abs(m[piv, col])) piv = i;
            for (int j = 0; j < 4; j++) { double tmp = m[col, j]; m[col, j] = m[piv, j]; m[piv, j] = tmp; }
            for (int i = 0; i < 3; i++)
            {
                if (i == col) continue;
                double f = m[i, col] / m[col, col];
                for (int j = col; j < 4; j++) m[i, j] -= f * m[col, j];
            }
        }
        return new[] { m[0, 3] / m[0, 0], m[1, 3] / m[1, 1], m[2, 3] / m[2, 2] };
    }
}
'@

# densidade -> (launcher legado px, camada adaptativa px = 108dp)
$densidades = [ordered]@{
  'mdpi'    = @(48, 108)
  'hdpi'    = @(72, 162)
  'xhdpi'   = @(96, 216)
  'xxhdpi'  = @(144, 324)
  'xxxhdpi' = @(192, 432)
}
foreach ($d in $densidades.Keys) {
  $dir = Join-Path $Res "mipmap-$d"
  New-Item -ItemType Directory -Force -Path $dir | Out-Null
  [UnitecIconGen]::Legado($Fonte, (Join-Path $dir 'ic_launcher.png'), $densidades[$d][0])
  [UnitecIconGen]::Frente($Fonte, (Join-Path $dir 'ic_launcher_foreground.png'), $densidades[$d][1])
  [UnitecIconGen]::Fundo($Fonte, (Join-Path $dir 'ic_launcher_background.png'), $densidades[$d][1])
  Write-Host "mipmap-$d ok"
}

$anydpi = Join-Path $Res 'mipmap-anydpi-v26'
New-Item -ItemType Directory -Force -Path $anydpi | Out-Null
$xml = @'
<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@mipmap/ic_launcher_background" />
    <foreground android:drawable="@mipmap/ic_launcher_foreground" />
</adaptive-icon>
'@
Set-Content -Path (Join-Path $anydpi 'ic_launcher.xml') -Value $xml -Encoding utf8
Write-Host 'Icones gerados.'

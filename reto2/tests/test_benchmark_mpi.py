"""Pruebas del flujo de medicion sin necesitar MPI ni conexion al cluster."""
import contextlib
import csv
import io
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

SCRIPTS = Path(__file__).resolve().parents[1] / "scripts"
sys.path.insert(0, str(SCRIPTS))
import benchmark_mpi as bench
from resumir_mpi import resumir


class LecturaYMapeo(unittest.TestCase):
    def test_normaliza_comas_y_tol_biblioteca(self):
        row = "aviso MPI\ndartboard_mpi;double;4;1000;3,1400000000;1,593e-03;0,000123\n"
        self.assertEqual(bench.leer_resultado(row, "dartboard_mpi", "double", 4, 1000),
                         (3.14, 0.001593, 0.000123))

    def test_rechaza_salida_duplicada_configuracion_y_tiempo_invalidos(self):
        valid = "dartboard_mpi;double;4;1000;3,1400000000;1,593e-03;0,000123"
        for row in (valid+"\n"+valid, valid.replace(";4;", ";8;"),
                    valid.replace("0,000123", "0"), valid.replace("0,000123", "nan"),
                    valid.replace("1,593e-03", "2")):
            with self.subTest(row=row), self.assertRaises(ValueError):
                bench.leer_resultado(row, "dartboard_mpi", "double", 4, 1000)

    def test_mapa_y_afinidad(self):
        hosts = ["head", "wn1", "wn2", "wn3"]
        for p in range(1, 5):
            cmd, usados = bench.lanzamiento(hosts, p)
            self.assertEqual(usados, hosts[:p])
            self.assertIn("ppr:1:node", cmd)
            self.assertIn("core", cmd)
        cmd, usados = bench.lanzamiento(hosts, 8)
        self.assertEqual(usados, hosts)
        self.assertIn("ppr:2:node", cmd)
        self.assertIn("--use-hwthread-cpus", cmd)
        with self.assertRaises(ValueError):
            bench.lanzamiento(hosts, 5)


class Integracion(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        (self.root / "bin").mkdir()
        (self.root / "scripts").mkdir()
        for alg in ("dartboard", "needles"):
            for tipo in ("serial", "mpi"):
                file = self.root / "bin" / f"{alg}_{tipo}"
                file.write_text("ejecutable de prueba", encoding="utf-8")
                file.chmod(0o755)
        for script in ("benchmark_mpi.py", "resumir_mpi.py"):
            shutil.copyfile(SCRIPTS / script, self.root / "scripts" / script)
        (self.root / "Makefile").write_text("# prueba\n", encoding="utf-8")
        self.commands = []

    def runner(self, cmd, **kwargs):
        self.commands.append(cmd)
        if "--version" in cmd:
            return subprocess.CompletedProcess(cmd, 0, "Open MPI (prueba)\n", "")
        if cmd[-1] == "hostname":
            return subprocess.CompletedProcess(cmd, 0, "head\nwn1\n", "")
        p = cmd[cmd.index("-np") + 1]
        n = cmd[cmd.index("-n") + 1]
        var = cmd[cmd.index("-v") + 1]
        prog = Path(cmd[cmd.index("-n") - 1]).name
        # Duraciones sinteticas: solo prueban agregacion y nunca son benchmarks reales.
        tiempo = 4.0 if prog.endswith("_serial") else 4.0 / int(p)
        return subprocess.CompletedProcess(cmd, 0,
            f"{prog};{var};{p};{n};3,1400000000;1,593e-03;{tiempo:.6f}\n", "")

    def correr(self, modo="escalado", fallar=False):
        dest = self.root / "corrida"
        argv = ["benchmark_mpi.py", "--salida", str(dest), "--modo", modo,
                "--sin-calentamiento", "--repeticiones", "2", "--semillas", "2",
                "--n-dartboard", "100000", "--n-needles", "100000"]
        if modo != "escalado":
            argv += ["--tamanos", "100000,200000"]
        runner = self.runner if not fallar else lambda cmd, **kw: subprocess.CompletedProcess(cmd, 1, "", "fallo")
        with patch.object(bench, "ROOT", self.root), \
             patch.object(bench, "__file__", str(self.root / "scripts" / "benchmark_mpi.py")), \
             patch.object(bench.shutil, "which", return_value="mpirun"), \
             patch.object(bench.subprocess, "run", side_effect=runner), \
             patch.object(sys, "argv", argv), contextlib.redirect_stdout(io.StringIO()):
            bench.main()
        return dest

    def test_escalado_genera_baselines_logs_y_estadisticas(self):
        dest = self.correr()
        with (dest / "crudos.csv").open(newline="", encoding="utf-8") as f:
            rows = list(csv.DictReader(f))
        self.assertEqual(len(rows), 20)
        self.assertEqual({r["semilla"] for r in rows}, {"42"})
        self.assertTrue(all((dest/r["log"]).is_file() for r in rows))
        with (dest / "speedup.csv").open(newline="", encoding="utf-8") as f:
            speeds = list(csv.DictReader(f))
        self.assertEqual(len(speeds), 8)
        for row in speeds:
            self.assertAlmostEqual(float(row["speedup"]), int(row["procesos"]), places=5)
            self.assertAlmostEqual(float(row["eficiencia"]), 1.0, places=5)
        with self.assertRaises(FileExistsError):
            resumir(dest / "crudos.csv", dest)

    def test_calidad_separa_semillas_y_no_inventa_speedup(self):
        dest = self.correr("calidad")
        with (dest / "calidad.csv").open(newline="", encoding="utf-8") as f:
            calidad = list(csv.DictReader(f))
        self.assertEqual(len(calidad), 4)
        self.assertTrue(all(r["semillas"] == "2" for r in calidad))
        with (dest / "speedup.csv").open(newline="", encoding="utf-8") as f:
            self.assertEqual(list(csv.DictReader(f)), [])

    def test_fallo_de_lanzamiento_se_conserva_y_se_propaga(self):
        with self.assertRaises(RuntimeError):
            self.correr(fallar=True)
        self.assertIn("fallo", (self.root / "corrida" / "logs" / "mpi_version.log").read_text())


if __name__ == "__main__":
    unittest.main()

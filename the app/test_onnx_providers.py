"""CPU-only unit tests for WDDM-safe ONNX Runtime CUDA provider and session options."""

import os
import unittest
from unittest.mock import patch

import onnx_providers as op


class OnnxProvidersTests(unittest.TestCase):
    def test_cuda_options_enforce_wddm_safe_defaults(self):
        opts = op.cuda_provider_options(mem_limit_mb=768)
        self.assertEqual(opts["device_id"], 0)
        self.assertEqual(opts["arena_extend_strategy"], "kSameAsRequested")
        self.assertEqual(opts["cudnn_conv_algo_search"], "HEURISTIC")
        self.assertEqual(opts["do_copy_in_default_stream"], "1")
        self.assertEqual(opts["gpu_mem_limit"], 768 * 1024 * 1024)

    def test_env_override_caps_mem_limit(self):
        with patch.dict(os.environ, {"AG_ONNX_GPU_MEM_LIMIT_MB": "512"}):
            opts = op.cuda_provider_options(mem_limit_mb=1536)
            self.assertEqual(opts["gpu_mem_limit"], 512 * 1024 * 1024)

    def test_force_cpu_env_skips_cuda(self):
        with patch.dict(os.environ, {"AG_ONNX_FORCE_CPU": "1"}):
            self.assertEqual(
                op.safe_onnx_providers(available=["CUDAExecutionProvider", "CPUExecutionProvider"]),
                ["CPUExecutionProvider"],
            )

    def test_providers_include_cuda_tuple_and_cpu_fallback(self):
        provs = op.safe_onnx_providers(
            mem_limit_mb=1024,
            available=["CUDAExecutionProvider", "CPUExecutionProvider"],
        )
        self.assertEqual(len(provs), 2)
        self.assertEqual(provs[0][0], "CUDAExecutionProvider")
        self.assertEqual(provs[0][1]["gpu_mem_limit"], 1024 * 1024 * 1024)
        self.assertEqual(provs[1], "CPUExecutionProvider")

    def test_providers_cpu_only_when_cuda_unavailable(self):
        provs = op.safe_onnx_providers(available=["CPUExecutionProvider"])
        self.assertEqual(provs, ["CPUExecutionProvider"])

    def test_session_options_disable_unbounded_cpu_arena_and_cap_threads(self):
        so = op.safe_session_options(max_threads=3)
        self.assertFalse(so.enable_cpu_mem_arena)
        self.assertTrue(so.enable_mem_pattern)
        self.assertLessEqual(so.intra_op_num_threads, 3)
        self.assertEqual(so.inter_op_num_threads, 1)


if __name__ == "__main__":
    unittest.main()

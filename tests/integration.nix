{ pkgs, app }:

let
  fixturePolicy = pkgs.writeText "fixture-policy.json" (builtins.toJSON {
    default = [ { type = "reject"; } ];
    transports.docker-archive."" = [ { type = "insecureAcceptAnything"; } ];
  });
  image = pkgs.dockerTools.buildLayeredImage {
    name = "systemd-cri-test";
    tag = "latest";
    contents = [ pkgs.pkgsStatic.busybox ];
  };
in
pkgs.testers.nixosTest {
  name = "systemd-cri-integration";

  nodes.machine = {
    environment.systemPackages = [ pkgs.cri-tools pkgs.skopeo ];
    virtualisation.memorySize = 2048;
    boot.supportedFilesystems = [ "overlay" ];

    services.dockerRegistry = {
      enable = true;
      listenAddress = "127.0.0.1";
      port = 5000;
    };

    systemd.services.systemd-cri = {
      wantedBy = [ "multi-user.target" ];
      path = [ pkgs.coreutils ];
      serviceConfig.ExecStart = "${app}/bin/systemd-cri";
    };
  };

  testScript = ''
    import json
    import shlex

    endpoint = "unix:///run/systemd-cri/cri.sock"
    crictl = f"crictl --runtime-endpoint {endpoint} --image-endpoint {endpoint}"

    def cri(*args):
        return machine.succeed(f"{crictl} {shlex.join(args)}").strip()

    def image_tags():
        images = json.loads(cri("images", "-o", "json")).get("images") or []
        return {tag for image in images for tag in image.get("repoTags", [])}

    def write_config(path, config):
        machine.succeed(f"printf '%s' {shlex.quote(json.dumps(config))} > {path}")

    machine.wait_for_unit("systemd-cri.service")
    machine.wait_for_file("/run/systemd-cri/cri.sock")
    cri("version")

    with subtest("Report the systemd cgroup driver over CRI"):
        assert cri("runtime-config").split() == ["cgroup", "driver:", "SYSTEMD"]

    with subtest("Create a pod sandbox backed by a running systemd unit"):
        pod_config = "/tmp/pod.json"
        write_config(pod_config, {
            "metadata": {"name": "test-pod", "namespace": "default", "uid": "test-pod"},
            "log_directory": "/var/log/test-pod",
        })
        pod_id = cri("runp", pod_config)
        pod_unit = f"cri-pod-{pod_id}.service"
        machine.succeed(f"systemctl is-active {pod_unit}")
        assert json.loads(cri("inspectp", pod_id))["status"]["state"] == "SANDBOX_READY"

    with subtest("Pull an image from the VM-local registry"):
        machine.wait_for_open_port(5000, "127.0.0.1", timeout=30)
        image_ref = "127.0.0.1:5000/systemd-cri-test:latest"
        machine.succeed(f"skopeo --policy ${fixturePolicy} copy --format oci --dest-tls-verify=false docker-archive:${image} docker://{image_ref}")
        cri("pull", image_ref)
        assert image_ref in image_tags()

    with subtest("Recover pod and image state after a daemon restart"):
        machine.succeed("systemctl restart systemd-cri.service")
        machine.wait_for_file("/run/systemd-cri/cri.sock")
        assert json.loads(cri("inspectp", pod_id))["status"]["state"] == "SANDBOX_READY"
        assert image_ref in image_tags()

    with subtest("Run a container from the image and clean up its unit and mount"):
        container_config = "/tmp/container.json"
        write_config(container_config, {
            "metadata": {"name": "test-container"},
            "image": {"image": image_ref},
            "command": ["/bin/sh", "-c"],
            "args": ["echo container-started; exec /bin/sleep infinity"],
            "log_path": "container.log",
        })
        container_id = cri("create", pod_id, container_config, pod_config)
        container_unit = f"cri-container-{container_id}.service"
        rootfs = f"/var/lib/systemd-cri/containers/{container_id}/rootfs"
        cri("start", container_id)
        machine.wait_until_succeeds("grep -Fx container-started /var/log/test-pod/container.log", timeout=30)
        machine.succeed(f"systemctl is-active {container_unit}")
        machine.succeed(f"mountpoint -q {rootfs}")
        assert json.loads(cri("inspect", container_id))["status"]["state"] == "CONTAINER_RUNNING"

        cri("stop", container_id)
        assert json.loads(cri("inspect", container_id))["status"]["state"] == "CONTAINER_EXITED"
        cri("rm", container_id)
        machine.fail(f"systemctl is-active {container_unit}")
        machine.fail(f"mountpoint -q {rootfs}")
        machine.fail(f"{crictl} inspect {container_id}")

    with subtest("Remove pod and image state"):
        cri("stopp", pod_id)
        assert json.loads(cri("inspectp", pod_id))["status"]["state"] == "SANDBOX_NOTREADY"
        cri("rmp", pod_id)
        machine.fail(f"systemctl is-active {pod_unit}")
        machine.fail(f"{crictl} inspectp {pod_id}")
        cri("rmi", image_ref)
        assert image_ref not in image_tags()
  '';
}

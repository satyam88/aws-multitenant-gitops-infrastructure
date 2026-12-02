# storage-classes

- `gp3` (base, **default**): EBS CSI, encrypted, `WaitForFirstConsumer` (volume follows the pod's
  AZ, so zone-pinned tenants keep their data in their zone).
- `efs-sc` (cluster overlay): EFS CSI dynamic access points on the cluster file system
  (`efsId` from Terraform), one directory per `<namespace>/<pvc>`.

vClusters see these classes through `sync.fromHost.storageClasses` and cannot create their own.

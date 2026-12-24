PKG_VERSION = release-1.14
TALOS_VERSION = v1.13.14
SBCOVERLAY_VERSION = main
FIRMWARE_EXT_VERSION = v1.14.9
KERNEL_VERSION = 6.18.60-talos
TOOLS_VERSION = v1.14.0-13-g8e313ce

CROSS_COMPILE ?= false

PLATFORM ?= linux/arm64
ifeq ($(CROSS_COMPILE), true)
	PLATFORM = linux/amd64
endif

REGISTRY ?= ghcr.io
REGISTRY_USERNAME ?= talos-rpi5

TAG ?= $(shell git describe --tags --exact-match)

PKG_REF = 0d77e6485fe37c621b9e4e227678239f5968bcdd
TALOS_REF =
SBCOVERLAY_REF = 6291415684546260d6ed4188c3039b34e99ae363

PKG_REPOSITORY = https://github.com/siderolabs/pkgs.git
TALOS_REPOSITORY = https://github.com/siderolabs/talos.git
SBCOVERLAY_REPOSITORY = https://github.com/DMaxter/sbc-raspberrypi.git

CHECKOUTS_DIRECTORY := $(PWD)/checkouts
PATCHES_DIRECTORY := $(PWD)/patches
EXTENSIONS_DIRECTORY := $(PWD)/extensions

PKGS_TAG = $(shell cd $(CHECKOUTS_DIRECTORY)/pkgs && git describe --tag --always --dirty --match v[0-9]\*)
TALOS_TAG = $(shell cd $(CHECKOUTS_DIRECTORY)/talos && git describe --tag --always --dirty --match v[0-9]\*)
SBCOVERLAY_TAG = $(shell cd $(CHECKOUTS_DIRECTORY)/sbc-raspberrypi && git describe --tag --always --dirty --match v[0-9]\*)-$(PKGS_TAG)

EXTENSIONS ?= $(REGISTRY)/$(REGISTRY_USERNAME)/raspberrypi-firmware:$(FIRMWARE_EXT_VERSION)
EXTENSION_ARGS = $(foreach ext,$(EXTENSIONS),--system-extension-image=$(ext))

#
# Help
#
.PHONY: help
help:
	@echo "checkouts        : Clone repositories required for the build"
	@echo "patches          : Apply all patches"
	@echo "kernel           : Build kernel"
	@echo "firmware-extension: Build Raspberry Pi firmware extension"
	@echo "overlay          : Build Raspberry Pi overlay"
	@echo "installer        : Build installer docker image and disk image"
	@echo "release          : Use only when building the final release, this will tag relevant images with the current Git tag."
	@echo "clean            : Clean up any remains"



#
# Checkouts
#
.PHONY: checkouts checkouts-clean
checkouts:
	git clone -c advice.detachedHead=false --branch "$(PKG_VERSION)" "$(PKG_REPOSITORY)" "$(CHECKOUTS_DIRECTORY)/pkgs"
	git clone -c advice.detachedHead=false --branch "$(TALOS_VERSION)" "$(TALOS_REPOSITORY)" "$(CHECKOUTS_DIRECTORY)/talos"
	git clone -c advice.detachedHead=false --branch "$(SBCOVERLAY_VERSION)" "$(SBCOVERLAY_REPOSITORY)" "$(CHECKOUTS_DIRECTORY)/sbc-raspberrypi"
	$(if $(PKG_REF),git -C "$(CHECKOUTS_DIRECTORY)/pkgs" -c advice.detachedHead=false checkout -q "$(PKG_REF)")
	$(if $(TALOS_REF),git -C "$(CHECKOUTS_DIRECTORY)/talos" -c advice.detachedHead=false checkout -q "$(TALOS_REF)")
	$(if $(SBCOVERLAY_REF),git -C "$(CHECKOUTS_DIRECTORY)/sbc-raspberrypi" -c advice.detachedHead=false checkout -q "$(SBCOVERLAY_REF)")

checkouts-clean:
	rm -rf "$(CHECKOUTS_DIRECTORY)/pkgs"
	rm -rf "$(CHECKOUTS_DIRECTORY)/talos"
	rm -rf "$(CHECKOUTS_DIRECTORY)/sbc-raspberrypi"



#
# Patches
#
.PHONY: patches-pkgs patches-talos patches
patches-pkgs:
	cd "$(CHECKOUTS_DIRECTORY)/pkgs" && \
		for f in $(sort $(wildcard $(PATCHES_DIRECTORY)/siderolabs/pkgs/*.patch)); do \
			git am "$$f" || exit 1; \
		done

patches-talos:
	cd "$(CHECKOUTS_DIRECTORY)/talos" && \
		for f in $(sort $(wildcard $(PATCHES_DIRECTORY)/siderolabs/talos/*.patch)); do \
			git am "$$f" || exit 1; \
		done

patches: patches-pkgs patches-talos


#
# Kernel
#
.PHONY: kernel
kernel:
	cd "$(CHECKOUTS_DIRECTORY)/pkgs" && \
		$(MAKE) \
			REGISTRY=$(REGISTRY) USERNAME=$(REGISTRY_USERNAME) PUSH=true \
			PLATFORM=$(PLATFORM) \
			CROSS_COMPILE=$(CROSS_COMPILE) \
			kernel

kernel-%:
	cd "$(CHECKOUTS_DIRECTORY)/pkgs" && \
		$(MAKE) \
			REGISTRY=$(REGISTRY) USERNAME=$(REGISTRY_USERNAME) PUSH=true \
			PLATFORM=$(PLATFORM) \
			CROSS_COMPILE=$(CROSS_COMPILE) \
			kernel-$*

cross-toolchain:
	cd "$(CHECKOUTS_DIRECTORY)/pkgs" && \
		$(MAKE) \
			REGISTRY=$(REGISTRY) USERNAME=$(REGISTRY_USERNAME) PUSH=true \
			PLATFORM=$(PLATFORM) \
			cross-toolchain

raspberrypi-firmware:
	cd "$(CHECKOUTS_DIRECTORY)/sbc-raspberrypi5" && \
		$(MAKE) \
			REGISTRY=$(REGISTRY) USERNAME=$(REGISTRY_USERNAME) PUSH=true \
			PLATFORM=$(PLATFORM) \
			CROSS_COMPILE=$(CROSS_COMPILE) \
			raspberrypi-firmware

#
# Firmware Extension
#
.PHONY: firmware-extension
firmware-extension:
	cd "$(EXTENSIONS_DIRECTORY)/raspberrypi-firmware" && \
		docker buildx build \
			--platform=linux/arm64 \
			--progress=auto \
			--push=true \
			--tag=$(REGISTRY)/$(REGISTRY_USERNAME)/raspberrypi-firmware:$(FIRMWARE_EXT_VERSION) \
			--build-arg REGISTRY=$(REGISTRY) \
			--build-arg USERNAME=$(REGISTRY_USERNAME) \
			--build-arg VERSION=$(PKGS_TAG) \
			--build-arg KERNEL_VERSION=$(KERNEL_VERSION) \
			.

.PHONY: overlay
overlay:
	@echo SBCOVERLAY_TAG = $(SBCOVERLAY_TAG)
	cd "$(CHECKOUTS_DIRECTORY)/sbc-raspberrypi" && \
		$(MAKE) \
			REGISTRY=$(REGISTRY) USERNAME=$(REGISTRY_USERNAME) TAG=$(SBCOVERLAY_TAG) PUSH=true \
			PKGS_PREFIX=$(REGISTRY)/$(REGISTRY_USERNAME) PKGS=$(PKGS_TAG) \
			TOOLS=$(TOOLS_VERSION) \
			INSTALLER_ARCH=arm64 PLATFORM=$(PLATFORM) \
			CROSS_COMPILE=$(CROSS_COMPILE) \
			sbc-raspberrypi


#
# Installer/Image
#
.PHONY: installer
installer:
	@if [ "$(CROSS_COMPILE)" = "true" ]; then \
		export DOCKER_DEFAULT_PLATFORM=linux/arm64; \
	fi; \
	cd "$(CHECKOUTS_DIRECTORY)/talos" && \
		$(MAKE) \
			REGISTRY=$(REGISTRY) USERNAME=$(REGISTRY_USERNAME) PUSH=true \
			TAG=$(TALOS_TAG) \
			PKG_KERNEL=$(REGISTRY)/$(REGISTRY_USERNAME)/kernel:$(PKGS_TAG) \
			INSTALLER_ARCH=arm64 PLATFORM=linux/arm64 \
			IMAGER_ARGS="--overlay-name=rpi_5 --overlay-image=$(REGISTRY)/$(REGISTRY_USERNAME)/sbc-raspberrypi:$(SBCOVERLAY_TAG) $(EXTENSION_ARGS)" \
			kernel initramfs imager installer-base installer && \
		docker \
			run --rm -t -v ./_out:/out -v /dev:/dev --privileged $(REGISTRY)/$(REGISTRY_USERNAME)/imager:$(TALOS_TAG) \
			rpi_5 --arch arm64 \
			--base-installer-image="$(REGISTRY)/$(REGISTRY_USERNAME)/installer:$(TALOS_TAG)" \
			--overlay-name="rpi_5" \
			--overlay-image="$(REGISTRY)/$(REGISTRY_USERNAME)/sbc-raspberrypi:$(SBCOVERLAY_TAG)" \
			$(EXTENSION_ARGS)



#
# Release
#
.PHONY: release
release:
	docker pull $(REGISTRY)/$(REGISTRY_USERNAME)/installer:$(TALOS_TAG) && \
		docker tag $(REGISTRY)/$(REGISTRY_USERNAME)/installer:$(TALOS_TAG) $(REGISTRY)/$(REGISTRY_USERNAME)/installer:$(TAG) && \
		docker push $(REGISTRY)/$(REGISTRY_USERNAME)/installer:$(TAG)



#
# Clean
#
.PHONY: clean
clean: checkouts-clean

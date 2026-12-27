ERASE		:=	\033[2K\r
BLUE		:=	\033[34m
YELLOW		:=	\033[33m
GREEN		:=	\033[32m
MAGENTA		:=	\033[35m
CYAN		:=	\033[36m
BOLD		:=	\033[1m
END			:=	\033[0m

NAME		= IoT

MAKEFLAGS	+= --no-print-directory

PART		?= p1
VAGRANT		= VAGRANT_DEFAULT_PROVIDER=libvirt vagrant
IOT_EXISTS	= k3d cluster list --no-headers 2>/dev/null | awk '$$1=="iot"{found=1} END{exit !found}'

all : help

help :
	@printf "$(BOLD)$(CYAN)=== $(NAME) Makefile ===$(END)\n"
	@printf "$(BLUE) > deps$(END)          Install all required tools (libvirt, Vagrant, Docker, K3d, kubectl)\n"
	@printf "$(BLUE) > p1 | p2$(END)       Boot Vagrant K3s environments (auto-halts the other)\n"
	@printf "$(BLUE) > p3 | bonus$(END)    Set up K3d + Argo CD (p3) and local GitLab CE (bonus)\n"
	@printf "$(BLUE) > status$(END)        Show status of Vagrant VMs and K3d/Argo CD/GitLab\n"
	@printf "$(BLUE) > stop-<part>$(END)   Stop/pause a single part (p1 | p2 | p3 | bonus)\n"
	@printf "$(BLUE) > clean-<part>$(END)  Destroy a single part (p1 | p2 | p3 | bonus)\n"
	@printf "$(BLUE) > clean$(END)         Stop all parts\n"
	@printf "$(BLUE) > fclean$(END)        Destroy all parts\n"
	@printf "$(BLUE) > re$(END)            Rebuild PART (default: p1; e.g. make re PART=p3)\n"

deps :
	@printf "$(BLUE) > Installing required dependencies...$(END)\n"
	@bash scripts/install-deps.sh
	@printf "$(ERASE)$(GREEN)--> Dependencies ready <--$(END)\n"

p1 :
	@if virsh list --state-running --name 2>/dev/null | grep -q '^p2_'; then \
		printf "$(YELLOW) > Halting p2 to avoid IP/RAM conflict...$(END)\n"; \
		cd p2 && $(VAGRANT) halt; \
	fi
	@printf "$(BLUE) > Starting p1 VMs in parallel...$(END)\n"
	@cd p1 && $(VAGRANT) up --parallel
	@bash scripts/check-p1.sh
	@printf "$(ERASE)$(GREEN)--> p1 ready (aderrajS + aderrajSW) <--$(END)\n"

p2 :
	@if virsh list --state-running --name 2>/dev/null | grep -q '^p1_'; then \
		printf "$(YELLOW) > Halting p1 to avoid IP/RAM conflict...$(END)\n"; \
		cd p1 && $(VAGRANT) halt; \
	fi
	@printf "$(BLUE) > Starting p2 VM...$(END)\n"
	@cd p2 && $(VAGRANT) up
	@bash scripts/check-p2.sh
	@printf "$(ERASE)$(GREEN)--> p2 ready (aderrajS) <--$(END)\n"

p3 :
	@printf "$(BLUE) > Setting up p3 (K3d + Argo CD)...$(END)\n"
	@bash p3/scripts/setup.sh
	@printf "$(ERASE)$(GREEN)--> p3 ready (http://localhost:8888) <--$(END)\n"

bonus :
	@printf "$(BLUE) > Setting up bonus (local GitLab + Argo CD)...$(END)\n"
	@bash bonus/scripts/setup.sh
	@printf "$(ERASE)$(GREEN)--> bonus ready (http://localhost:8888) <--$(END)\n"

status :
	@printf "$(BOLD)$(CYAN)=== p1 ===$(END)\n"
	@cd p1 && $(VAGRANT) status
	@printf "$(BOLD)$(CYAN)=== p2 ===$(END)\n"
	@cd p2 && $(VAGRANT) status
	@printf "$(BOLD)$(CYAN)=== p3 / bonus (k3d) ===$(END)\n"
	@k3d cluster list 2>/dev/null || printf "$(YELLOW)k3d unavailable$(END)\n"
	@if $(IOT_EXISTS); then \
		kubectl --context=k3d-iot get ns 2>/dev/null || true; \
		kubectl --context=k3d-iot get applications -n argocd 2>/dev/null || true; \
		kubectl --context=k3d-iot get pods,svc -n dev 2>/dev/null || true; \
		kubectl --context=k3d-iot get pods,svc,pvc -n gitlab 2>/dev/null || true; \
	fi

stop-p1 stop-p2 stop-p3 stop-bonus clean-p1 clean-p2 clean-p3 clean-bonus :
	@bash scripts/lifecycle.sh $@

# --------------------------------- Global ---------------------------------- #

clean : stop-p1 stop-p2 stop-p3
	@printf "$(MAGENTA)-->	all environments stopped$(END)\n"

fclean : clean-p1 clean-p2 clean-p3
	@printf "$(MAGENTA)-->	all environments destroyed$(END)\n"

re : clean-$(PART)
	@$(MAKE) $(PART)

.PHONY: all help deps p1 p2 p3 bonus status \
	stop-p1 stop-p2 stop-p3 stop-bonus \
	clean-p1 clean-p2 clean-p3 clean-bonus \
	clean fclean re
